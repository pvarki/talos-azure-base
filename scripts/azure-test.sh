#!/usr/bin/env bash
# Usage: scripts/azure-test.sh COMMAND
# Run it from the repository root as `nix run .#azure-test -- COMMAND`, which
# brings talosctl, kubectl and azcopy. `az` (logged in) comes from your
# environment; the dev shell has it.
#
# A one-off test node in Azure, made with `az` alone: no gallery, no storage
# account and no Terraform. The image is uploaded straight into a managed
# disk. For anything that is meant to last, publish the image and use the
# Terraform module instead (README, "Use the module").
#
# Commands:
#   ip       Reserve the public address and print it. `up` does this too;
#            run it alone to set up DNS before the node exists.
#   up       Create whatever is missing: address, network, firewall rules,
#            image, VM. Then configure and bootstrap the node and wait for
#            the cluster. Safe to run again after a failure.
#   status   List the Azure resources this script made.
#   env      Print the TALOSCONFIG and KUBECONFIG exports and nothing else.
#   destroy  Delete everything this script made, the address included, and
#            the local directory with the cluster's secrets.
#
# Settings, all optional:
#   AZURE_TEST_RG           resource group, which must exist (rg-nb-dev)
#   AZURE_TEST_NAME         prefix of every resource name (talos-test)
#   AZURE_TEST_SIZE         VM size (Standard_D4ads_v5: 4 CPUs, 16 GB)
#   AZURE_TEST_DISK_GB      OS disk size (128)
#   AZURE_TEST_ADMIN_CIDR   who may reach the Talos API (50000) and the
#                           Kubernetes API (6443); default: the public
#                           address of this machine, asked from api.ipify.org
#   AZURE_TEST_VHD          path to an existing VHD file (builds .#vhd)
#
# Open to everyone are the ports of the platform, the same list as in the
# k3s deployment's firewall rules. There is no SSH: Talos has none.
#
# Everything local is in _out/azure-test/<name> (git-ignored): the cluster
# secrets, the machine config, talosconfig and kubeconfig.
set -euo pipefail

usage() {
  sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "${BASH_SOURCE[0]}" >&2
  exit 2
}
die() {
  echo "azure-test: $*" >&2
  exit 1
}
say() { echo "azure-test: $*" >&2; }

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/talos-config.sh
source "$here/talos-config.sh"

rg=${AZURE_TEST_RG:-rg-nb-dev}
name=${AZURE_TEST_NAME:-talos-test}
size=${AZURE_TEST_SIZE:-Standard_D4ads_v5}
disk_gb=${AZURE_TEST_DISK_GB:-128}
module=modules/talos-single-node
dir=_out/azure-test/$name
tags=(purpose=talos-azure-base-test)

# name:protocol:priority:ports, as in the k3s deployment (vnet.tf).
public_rules=(
  "traefik:Tcp:1000:80 443"
  "keycloak:Tcp:1002:9443"
  "tak:Tcp:1010:8089 8090-8094 8443 9000-9002"
  "matrix-rtc-tcp:Tcp:1020:5349 7881"
  "matrix-rtc-udp:Udp:1021:3478 7882"
  "mediamtx-tcp:Tcp:1030:1936 8322 8890 9888 9889 9996 9997"
  "mediamtx-udp:Udp:1031:8890"
  "mumble:Tcp:1040:64738"
)

[[ -d $module && -f versions.json ]] || die "run this from the repository root"
[[ $name =~ ^[a-z][a-z0-9-]{1,30}$ ]] || die "AZURE_TEST_NAME is not usable: [$name]"
cmd=${1:-}
(($# <= 1)) || usage

t() { talosctl --talosconfig "$dir/talosconfig" "$@"; }
k() { kubectl --kubeconfig "$dir/kubeconfig" "$@"; }
# exists AZ_ARGS...: whether an `az ... show` finds its resource.
exists() { az "$@" --output none 2>/dev/null; }
require_rg() {
  exists group show -n "$rg" ||
    die "resource group [$rg] not found; are you logged in (az login)?"
}
cleanup_upload_disk() {
  if exists disk show -g "$rg" -n "$name-upload"; then
    az disk revoke-access -g "$rg" -n "$name-upload" --output none 2>/dev/null || true
    az disk delete -g "$rg" -n "$name-upload" --yes --output none
  fi
}
wait_until() {
  local deadline=$((SECONDS + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    ((SECONDS < deadline)) || return 1
    sleep 2
  done
}

public_ip() {
  if ! exists network public-ip show -g "$rg" -n "$name-ip"; then
    say "reserving the public address"
    az network public-ip create -g "$rg" -n "$name-ip" --sku Standard --allocation-method Static \
      --version IPv4 --tags "${tags[@]}" --output none
  fi
  az network public-ip show -g "$rg" -n "$name-ip" --query ipAddress --output tsv
}

network() {
  local rule rname protocol priority ports admin
  if ! exists network nsg show -g "$rg" -n "$name-nsg"; then
    say "creating the firewall rules"
    az network nsg create -g "$rg" -n "$name-nsg" --tags "${tags[@]}" --output none
    for rule in "${public_rules[@]}"; do
      IFS=: read -r rname protocol priority ports <<<"$rule"
      # shellcheck disable=SC2086
      az network nsg rule create -g "$rg" --nsg-name "$name-nsg" -n "$rname" --priority "$priority" \
        --direction Inbound --access Allow --protocol "$protocol" --source-address-prefixes '*' \
        --destination-port-ranges $ports --output none
    done
  fi
  admin=${AZURE_TEST_ADMIN_CIDR:-$(curl -fsS --max-time 20 https://api.ipify.org)/32}
  [[ $admin =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$ && $admin != */0 ]] ||
    die "the admin network is not usable: [$admin]"
  say "the Talos and Kubernetes APIs are open to $admin only"
  # create also updates, so a new admin address takes effect on the next `up`.
  az network nsg rule create -g "$rg" --nsg-name "$name-nsg" -n admin --priority 500 \
    --direction Inbound --access Allow --protocol Tcp --source-address-prefixes "$admin" \
    --destination-port-ranges 6443 50000 --output none
  if ! exists network vnet show -g "$rg" -n "$name-vnet"; then
    say "creating the network"
    az network vnet create -g "$rg" -n "$name-vnet" --address-prefixes 10.50.0.0/16 \
      --subnet-name node --subnet-prefixes 10.50.0.0/24 --tags "${tags[@]}" --output none
  fi
  if ! exists network nic show -g "$rg" -n "$name-nic"; then
    az network nic create -g "$rg" -n "$name-nic" --vnet-name "$name-vnet" --subnet node \
      --network-security-group "$name-nsg" --public-ip-address "$name-ip" \
      --tags "${tags[@]}" --output none
  fi
}

# The VHD uploaded into a managed disk, and an image made of it: only a VM
# made from an image is given custom data, one that is handed a disk is not.
image() {
  local vhd bytes sas
  exists image show -g "$rg" -n "$name-image" && return 0
  cleanup_upload_disk
  if [[ -n ${AZURE_TEST_VHD:-} ]]; then
    vhd=$AZURE_TEST_VHD
  else
    say "building the image (.#vhd)"
    mkdir -p "$dir"
    nix build .#vhd --out-link "$dir/image"
    vhd=$dir/image/azure-amd64.vhd
  fi
  [[ -f $vhd && -r $vhd ]] || die "VHD not found: [$vhd]"
  bytes=$(stat -L -c %s "$vhd")
  az disk create -g "$rg" -n "$name-upload" --upload-type Upload --upload-size-bytes "$bytes" \
    --sku Standard_LRS --os-type Linux --hyper-v-generation V2 --tags "${tags[@]}" --output none
  say "uploading the image ($((bytes / 1073741824)) GiB virtual; only what is written is sent)"
  sas=$(az disk grant-access -g "$rg" -n "$name-upload" --access-level Write \
    --duration-in-seconds 14400 --query accessSAS --output tsv)
  [[ $sas == https://* ]] || die "no upload address for the disk"
  # The address is a credential: keep it out of azcopy's output on failure.
  azcopy copy "$vhd" "$sas" --blob-type PageBlob --output-level essential >&2 ||
    die "the upload failed; run \`up\` again"
  az disk revoke-access -g "$rg" -n "$name-upload" --output none
  az image create -g "$rg" -n "$name-image" --source "$name-upload" --os-type Linux \
    --hyper-v-generation V2 --tags "${tags[@]}" --output none
  az disk delete -g "$rg" -n "$name-upload" --yes --output none
}

# The machine config as the module builds it, with the public address as
# the endpoint and in the certificates.
make_config() {
  local ip=$1 private_ip
  # The endpoint is where talosctl connects; the node is the address the
  # Talos API there passes the request on to. That must be the private
  # address: a VM in Azure cannot reach its own public one.
  private_ip=$(az network nic show -g "$rg" -n "$name-nic" \
    --query 'ipConfigurations[0].privateIPAddress' --output tsv)
  make_talos_config "$dir" "$name" "https://$ip:6443" "$ip" "$private_ip"
}

vm() {
  exists vm show -g "$rg" -n "$name" && return 0
  # Azure wants an admin key. Talos has no SSH and ignores it.
  [[ -f $dir/unused-key ]] || ssh-keygen -q -t rsa -b 4096 -N '' -C unused -f "$dir/unused-key"
  say "creating the VM ($size)"
  az vm create -g "$rg" -n "$name" --image "$name-image" --size "$size" --nics "$name-nic" \
    --security-type Standard --os-disk-name "$name-os" --os-disk-size-gb "$disk_gb" \
    --storage-sku Premium_LRS --os-disk-delete-option Delete \
    --admin-username talos --ssh-key-values "$dir/unused-key.pub" \
    --enable-agent false --custom-data "$dir/base.yaml" --tags "${tags[@]}" --output none
  # Talos has no SSH, so the serial log is the only view of a failed boot.
  az vm boot-diagnostics enable -g "$rg" -n "$name" --output none
  rm -f "$dir/bootstrapped"
}

talos_up() { t version; }
node_ready() { k get nodes | grep -q ' Ready'; }
pods_ready() { k wait --for=condition=Ready pods --all "$@" --timeout=10s; }

bring_up() {
  local first=
  [[ -f $dir/bootstrapped ]] || first=1
  say "waiting for Talos"
  wait_until 600 talos_up ||
    die "Talos did not answer; try: az vm boot-diagnostics get-boot-log -g $rg -n $name"
  if [[ -n $first ]]; then
    t apply-config --file "$dir/full.yaml" >&2
    t bootstrap >&2
    touch "$dir/bootstrapped"
  fi
  wait_until 180 t kubeconfig --force "$dir/kubeconfig" || die "could not fetch a kubeconfig"
  say "waiting for the node"
  wait_until 600 node_ready || die "the node did not become Ready; try: kubectl get nodes"
  if [[ -n $first ]]; then
    say "waiting for the pods"
    wait_until 600 pods_ready -A || die "not every pod became ready; try: kubectl get pods -A"
  else
    wait_until 600 pods_ready -n kube-system ||
      say "not every kube-system pod is ready yet; try: kubectl get pods -A"
  fi
  k get nodes >&2
}

print_env() {
  local abs
  abs=$(cd "$dir" && pwd)
  echo "export TALOSCONFIG=$abs/talosconfig"
  echo "export KUBECONFIG=$abs/kubeconfig"
}

case $cmd in
  ip)
    public_ip
    ;;
  up)
    require_rg
    ip=$(public_ip)
    say "public address: $ip"
    network
    image
    # A node that exists keeps the config it was made with.
    exists vm show -g "$rg" -n "$name" || make_config "$ip"
    vm
    bring_up
    say "ready at $ip. To use it from this shell:"
    print_env
    ;;
  status)
    az resource list -g "$rg" --query "[?starts_with(name, '$name')].{name:name, type:type}" --output table
    ;;
  env)
    [[ -f $dir/talosconfig ]] || die "no node; \`up\` creates one"
    print_env
    ;;
  destroy)
    require_rg
    say "deleting everything named $name-* in $rg"
    ! exists vm show -g "$rg" -n "$name" || az vm delete -g "$rg" -n "$name" --yes --output none
    ! exists disk show -g "$rg" -n "$name-os" || az disk delete -g "$rg" -n "$name-os" --yes --output none
    ! exists network nic show -g "$rg" -n "$name-nic" || az network nic delete -g "$rg" -n "$name-nic" --output none
    ! exists network vnet show -g "$rg" -n "$name-vnet" || az network vnet delete -g "$rg" -n "$name-vnet" --output none
    ! exists network nsg show -g "$rg" -n "$name-nsg" || az network nsg delete -g "$rg" -n "$name-nsg" --output none
    ! exists network public-ip show -g "$rg" -n "$name-ip" || az network public-ip delete -g "$rg" -n "$name-ip" --output none
    ! exists image show -g "$rg" -n "$name-image" || az image delete -g "$rg" -n "$name-image" --output none
    cleanup_upload_disk
    rm -rf "$dir"
    say "done"
    ;;
  *) usage ;;
esac
