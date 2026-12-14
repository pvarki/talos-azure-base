#!/usr/bin/env bash
# Usage: scripts/vm.sh COMMAND [OPTION...]
# Run it from the repository root as `nix run .#vm -- COMMAND`, which brings
# QEMU, the firmware, talosctl and kubectl. `task vm:up` and friends do that.
#
# Runs the built image as a single-node cluster in a local QEMU/KVM VM, with
# no Azure and no Terraform, to test an image, an add-on change or a platform
# deploy before anything is published. docs/local-vm-test.md says what the
# test covers.
#
# Commands:
#   up       Create the VM if there is none, start it and wait until the
#            cluster is ready. On a stopped VM it just starts it again.
#            A new node must then have every extension in extensions.nix;
#            every `up` checks that until it has passed once.
#   down     Shut the VM down. The disk keeps the cluster.
#   reset    Throw the node away and bring up a fresh one from the current
#            image, patches and manifests, with the same cluster secrets.
#   destroy  Stop the VM and delete its directory, secrets included.
#   status   Say whether the VM exists and runs.
#   env      Print the TALOSCONFIG and KUBECONFIG exports and nothing else.
#   config   Only generate the machine config and the provisioning CD.
#
# Options of `up` and `reset`:
#   --memory MiB   VM memory (default 12288; 6144 is enough for a bare cluster)
#   --cpus N       VM CPUs (default 4)
#   --real-ports   Forward host ports 80 and 443 instead of 8080 and 8443
#   --disk SIZE    Disk size for a new node, like 60G (default 60G)
#   --test-image   Build a new node from tests/images.nix, not images.nix
#
# How it works. The image runs with talos.platform=azure, so on first boot it
# looks for Azure custom data: an ovf-env.xml file on a UDF-formatted CD. The
# script puts the base machine config there. After that it does what the
# Terraform module does: push the full config (the base plus the add-on
# manifests), bootstrap, fetch a kubeconfig.
#
# A node on Azure also asks two Azure servers about itself, and on a first
# boot waits three minutes for one of them. vm-azure.sh answers for both,
# through two extra network cards that carry nothing else (see `boot`).
#
# Everything lives in _out/vmtest (or $VM_DIR): the cluster secrets, the
# configs, the CD and the disk, which is a copy-on-write overlay on the VHD
# in the Nix store.
#
# The export lines go to stdout and everything else to stderr, so
# `eval "$(nix run .#vm -- env)"` points talosctl and kubectl at the VM.
set -euo pipefail

usage() {
  sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "${BASH_SOURCE[0]}" >&2
  exit 2
}
die() {
  echo "vm: $*" >&2
  exit 1
}
say() { echo "vm: $*" >&2; }

name=talos-vmtest
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/talos-config.sh
source "$here/talos-config.sh"
module=modules/talos-single-node
dir=${VM_DIR:-_out/vmtest}

[[ -d $module && -f versions.json ]] || die "run this from the repository root"
[[ -n $dir && $dir != / ]] || die "VM_DIR is not usable: [$dir]"

cmd=${1:-}
(($#)) && shift
memory=12288
cpus=4
disk=60G
attr=vhd
real_ports=
new_node_options=()
while (($#)); do
  case $cmd in
    up | reset) ;;
    *) echo "vm: [$cmd] takes no arguments, got [$1]" >&2; exit 2 ;;
  esac
  case $1 in
    --memory | --cpus | --disk)
      (($# >= 2)) || { echo "vm: $1 needs a value" >&2; exit 2; }
      case $1 in
        --memory) memory=$2 ;;
        --cpus) cpus=$2 ;;
        --disk) disk=$2; new_node_options+=("$1") ;;
      esac
      shift 2
      ;;
    --real-ports) real_ports=1; shift ;;
    --test-image) attr=vhd-test; new_node_options+=("$1"); shift ;;
    *) echo "vm: unknown argument [$1]" >&2; exit 2 ;;
  esac
done
[[ $memory =~ ^[1-9][0-9]*$ ]] || { echo "vm: --memory is a number of MiB, got [$memory]" >&2; exit 2; }
[[ $cpus =~ ^[1-9][0-9]*$ ]] || { echo "vm: --cpus is a number, got [$cpus]" >&2; exit 2; }
[[ $disk =~ ^[1-9][0-9]*G$ ]] || { echo "vm: --disk is a size in GiB like 60G, got [$disk]" >&2; exit 2; }

t() { talosctl --talosconfig "$dir/talosconfig" "$@"; }
k() { kubectl --kubeconfig "$dir/kubeconfig" "$@"; }

# The pid of the VM's QEMU process, if it is running.
vm_pid() {
  local pid
  [[ -f $dir/qemu.pid ]] || return 1
  pid=$(<"$dir/qemu.pid")
  [[ $pid =~ ^[0-9]+$ && -r /proc/$pid/cmdline ]] || return 1
  tr '\0' ' ' <"/proc/$pid/cmdline" | grep -q -- "-name $name " || return 1
  echo "$pid"
}

# wait_until SECONDS CMD...: runs CMD every few seconds until it succeeds.
wait_until() {
  local deadline=$((SECONDS + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    ((SECONDS < deadline)) || return 1
    sleep 4
  done
}

print_env() {
  local abs
  abs=$(cd "$dir" && pwd)
  echo "export TALOSCONFIG=$abs/talosconfig"
  echo "export KUBECONFIG=$abs/kubeconfig"
}

# The machine config, as the module builds it, and the provisioning CD.
#   base.yaml  the module's patches; small enough for custom data
#   full.yaml  base.yaml plus the add-ons as inline manifests
# 127.0.0.1 goes into the certificates because the node is reached through
# port forwards on localhost.
make_config() {
  make_talos_config "$dir" vmtest https://127.0.0.1:6443 127.0.0.1 127.0.0.1
  mkdir -p "$dir/cd"
  cat >"$dir/cd/ovf-env.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<Environment xmlns="http://schemas.dmtf.org/ovf/environment/1" xmlns:oe="http://schemas.dmtf.org/ovf/environment/1" xmlns:wa="http://schemas.microsoft.com/windowsazure" xmlns:i="http://www.w3.org/2001/XMLSchema-instance">
  <wa:ProvisioningSection>
    <wa:Version>1.0</wa:Version>
    <LinuxProvisioningConfigurationSet xmlns="http://schemas.microsoft.com/windowsazure" xmlns:i="http://www.w3.org/2001/XMLSchema-instance">
      <ConfigurationSetType>LinuxProvisioningConfiguration</ConfigurationSetType>
      <HostName>vmtest</HostName>
      <UserName>talos</UserName>
      <DisableSshPasswordAuthentication>true</DisableSshPasswordAuthentication>
      <CustomData>$(base64 -w0 "$dir/base.yaml")</CustomData>
    </LinuxProvisioningConfigurationSet>
  </wa:ProvisioningSection>
</Environment>
EOF
  genisoimage -quiet -udf -V PROVISION -o "$dir/provision.iso" "$dir/cd"
}

# A new node: config, CD and an empty overlay on the current image.
make_node() {
  say "building the image (.#$attr)"
  mkdir -p "$dir"
  nix build ".#$attr" --out-link "$dir/image"
  make_config
  qemu-img create -q -f qcow2 -b "$(readlink -f "$dir/image")/azure-amd64.vhd" -F vpc \
    "$dir/disk.qcow2" "$disk"
  install -m 644 "$VM_FIRMWARE/OVMF_VARS.fd" "$dir/vars.fd"
  rm -f "$dir/bootstrapped" "$dir/kubeconfig" "$dir/serial.log"
  # Removed once the node's extensions have passed check_extensions.
  touch "$dir/extensions-unchecked"
}

boot() {
  local abs http=8080 https=8443 floor azure
  [[ -r /dev/kvm && -w /dev/kvm ]] || die "/dev/kvm is not usable by this user"
  if [[ -n $real_ports ]]; then
    http=80
    https=443
    floor=$(</proc/sys/net/ipv4/ip_unprivileged_port_start)
    ((floor <= 80)) ||
      die "ports 80 and 443 need: sudo sysctl -w net.ipv4.ip_unprivileged_port_start=80"
  fi
  abs=$(cd "$dir" && pwd)
  # The two Azure servers the node asks on a first boot, answered by
  # vm-azure.sh so that it does not wait three minutes for them. QEMU only
  # hands an address to a program if the address is in the network of the
  # card, so each server gets a card of its own. `restrict` keeps a default
  # route and DNS off those cards. QEMU splits the command at spaces.
  [[ "$BASH$here$abs" != *[[:space:]\'\"\\]* ]] ||
    die "the path of this repository or of $dir has a space, a quote or a backslash in it"
  azure="$BASH $here/vm-azure.sh $abs/azure.log"
  azure=${azure//,/,,}
  : >"$abs/azure.log"
  qemu-system-x86_64 -name "$name" -machine q35,accel=kvm -cpu host -smp "$cpus" -m "$memory" \
    -drive "if=pflash,format=raw,readonly=on,file=$VM_FIRMWARE/OVMF_CODE.fd" \
    -drive "if=pflash,format=raw,file=$abs/vars.fd" \
    -device virtio-scsi-pci,id=scsi0 \
    -drive "if=none,id=os,file=$abs/disk.qcow2,format=qcow2,discard=unmap" \
    -device scsi-hd,drive=os,bus=scsi0.0 \
    -drive "if=none,id=cd,file=$abs/provision.iso,format=raw,media=cdrom,readonly=on" \
    -device scsi-cd,drive=cd,bus=scsi0.0 \
    -netdev "user,id=n0,hostfwd=tcp:127.0.0.1:50000-:50000,hostfwd=tcp:127.0.0.1:6443-:6443,hostfwd=tcp:127.0.0.1:$http-:80,hostfwd=tcp:127.0.0.1:$https-:443" \
    -device virtio-net-pci,netdev=n0 \
    -netdev "user,id=imds,net=169.254.169.0/24,restrict=on,guestfwd=tcp:169.254.169.254:80-cmd:$azure" \
    -device virtio-net-pci,netdev=imds \
    -netdev "user,id=wire,net=168.63.129.0/24,restrict=on,guestfwd=tcp:168.63.129.16:80-cmd:$azure" \
    -device virtio-net-pci,netdev=wire \
    -display none -serial "file:$abs/serial.log" \
    -monitor "unix:$abs/monitor.sock,server,nowait" -pidfile "$abs/qemu.pid" -daemonize
  vm_pid >/dev/null || die "QEMU did not start"
  say "started with $cpus CPUs and $memory MiB; console in $dir/serial.log"
  say "forwards: Talos 50000, Kubernetes 6443, HTTP $http, HTTPS $https, all on 127.0.0.1"
}

talos_up() { vm_pid >/dev/null && t version; }
node_ready() { k get nodes | grep -q ' Ready'; }
pods_ready() { k wait --for=condition=Ready pods --all "$@" --timeout=10s; }

# Fails unless the node has every extension in extensions.nix. The vm app
# puts their names, as the node lists them, in VM_EXTENSIONS.
check_extensions() {
  local have name missing=()
  have=$(t get extensions -o json | jq -r .spec.metadata.name) ||
    die "could not list the node's extensions; try: talosctl get extensions"
  for name in $VM_EXTENSIONS; do
    grep -qxF -- "$name" <<<"$have" || missing+=("$name")
  done
  ((${#missing[@]} == 0)) ||
    die "the node lacks the extensions.nix extension(s) ${missing[*]}; it has [${have//$'\n'/ }]"
  say "extensions present: ${VM_EXTENSIONS:-none listed}"
}

# Push the full config and bootstrap on a new node, then wait for the cluster.
bring_up() {
  local first=
  [[ -f $dir/bootstrapped ]] || first=1
  say "waiting for Talos"
  wait_until 600 talos_up ||
    die "Talos did not answer; see $dir/serial.log$(vm_pid >/dev/null || echo ' (QEMU has exited)')"
  if [[ -n $first ]]; then
    t apply-config --file "$dir/full.yaml" >&2
    t bootstrap >&2
    touch "$dir/bootstrapped"
  fi
  wait_until 120 t kubeconfig --force "$dir/kubeconfig" || die "could not fetch a kubeconfig"
  say "waiting for the node"
  wait_until 420 node_ready || die "the node did not become Ready; try: kubectl get nodes"
  if [[ -n $first ]]; then
    say "waiting for the pods"
    wait_until 420 pods_ready -A || die "not every pod became ready; try: kubectl get pods -A"
  else
    # Whatever was deployed may have pods that never get ready; only the
    # system's own are waited for.
    wait_until 420 pods_ready -n kube-system ||
      say "not every kube-system pod is ready yet; try: kubectl get pods -A"
  fi
  # A new node is checked, and checked again on every `up` until it passes,
  # so a failed check is never followed by "ready". After that it is not
  # checked, nor is a node made by an older vm.sh: either may come from an
  # image built before extensions.nix changed.
  if [[ -f $dir/extensions-unchecked ]]; then
    check_extensions
    rm "$dir/extensions-unchecked"
  fi
  k get nodes >&2
  say "ready. To use it from this shell:"
  print_env
}

kill_vm() {
  local pid
  pid=$(vm_pid) || return 0
  kill "$pid" 2>/dev/null || true
  wait_until 12 not_running || kill -9 "$pid" 2>/dev/null || true
}
not_running() { ! vm_pid >/dev/null; }

case $cmd in
  up)
    : "${VM_FIRMWARE:?is not set; run this as: nix run .#vm -- up}"
    : "${VM_EXTENSIONS?is not set; run this as: nix run .#vm -- up}"
    if [[ -f $dir/disk.qcow2 ]] && ((${#new_node_options[@]})); then
      say "${new_node_options[*]} ignored: the node exists; \`reset\` makes a new one"
    fi
    if vm_pid >/dev/null; then
      say "already running; it keeps the memory, CPUs and ports it was started with"
    else
      [[ -f $dir/disk.qcow2 ]] || make_node
      boot
    fi
    bring_up
    ;;
  reset)
    : "${VM_FIRMWARE:?is not set; run this as: nix run .#vm -- reset}"
    : "${VM_EXTENSIONS?is not set; run this as: nix run .#vm -- reset}"
    kill_vm
    rm -f "$dir/disk.qcow2"
    make_node
    boot
    bring_up
    ;;
  down)
    if ! vm_pid >/dev/null; then
      say "not running"
      exit 0
    fi
    say "shutting down"
    t shutdown --wait=false >/dev/null 2>&1 || true
    wait_until 120 not_running || {
      say "still running after 120 s; ending QEMU"
      kill_vm
    }
    say "stopped; the disk is kept"
    ;;
  destroy)
    kill_vm
    rm -rf "$dir"
    say "removed $dir"
    ;;
  status)
    if pid=$(vm_pid); then
      say "running (pid $pid)"
    elif [[ -f $dir/disk.qcow2 ]]; then
      say "stopped; \`up\` starts it again"
    else
      say "no VM; \`up\` creates one"
    fi
    ;;
  env)
    [[ -f $dir/talosconfig ]] || die "no VM; \`up\` creates one"
    print_env
    ;;
  config)
    make_config
    say "wrote $dir/base.yaml, $dir/full.yaml and $dir/provision.iso"
    ;;
  *) usage ;;
esac
