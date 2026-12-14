source "$(dirname "$0")/lib.sh"

# scripts/azure-test.sh with az, azcopy, talosctl, kubectl, ssh-keygen, nix and
# curl played by stand-ins inside a temporary repo copy under _out/tmp.

root=$PWD
T=$root/_out/tmp/test_azure_test
rm -rf "$T"
mkdir -p "$T/bin" "$T/repo" "$T/state" "$T/fake-vhd-store"
trap 'rm -rf "$T"' EXIT
export T

ln -s "$root/scripts" "$T/repo/scripts"
ln -s "$root/modules" "$T/repo/modules"
ln -s "$root/versions.json" "$T/repo/versions.json"
truncate -s 1073741824 "$T/fake-vhd-store/azure-amd64.vhd"

stub() {
  { printf '#!%s\nset -euo pipefail\n' "$BASH"; cat; } >"$T/bin/$1"
  chmod +x "$T/bin/$1"
}

stub az <<'STUB'
echo "$*" >>"$T/az.log"
state=$T/state

arg_val() {
  local flag=$1
  shift
  while (($#)); do
    if [[ $1 == "$flag" ]]; then
      echo "$2"
      return 0
    fi
    shift
  done
  return 1
}

name=$(arg_val -n "$@" || arg_val --name "$@" || true)

case "$1 ${2:-}" in
  "group show")
    [[ -e "$state/group:$name" ]]
    ;;
  "resource list")
    echo "Name          Type"
    echo "$name-ip      Microsoft.Network/publicIPAddresses"
    ;;
  "network public-ip")
    case $3 in
      show)
        [[ -e "$state/public-ip:$name" ]] || exit 1
        if [[ "$*" == *"--query ipAddress"* ]]; then
          echo "203.0.113.10"
        fi
        ;;
      create) touch "$state/public-ip:$name" ;;
      delete) rm -f "$state/public-ip:$name" ;;
      *) echo "unexpected: az $*" >&2; exit 1 ;;
    esac
    ;;
  "network nsg")
    case $3 in
      show) [[ -e "$state/nsg:$name" ]] ;;
      create) touch "$state/nsg:$name" ;;
      delete) rm -f "$state/nsg:$name" ;;
      rule)
        [[ $4 == create ]] || { echo "unexpected: az $*" >&2; exit 1; }
        touch "$state/nsg-rule:$name"
        ;;
      *) echo "unexpected: az $*" >&2; exit 1 ;;
    esac
    ;;
  "network vnet")
    case $3 in
      show) [[ -e "$state/vnet:$name" ]] ;;
      create) touch "$state/vnet:$name" ;;
      delete) rm -f "$state/vnet:$name" ;;
      *) echo "unexpected: az $*" >&2; exit 1 ;;
    esac
    ;;
  "network nic")
    case $3 in
      show)
        [[ -e "$state/nic:$name" ]] || exit 1
        if [[ "$*" == *"privateIPAddress"* ]]; then
          echo "10.50.0.4"
        fi
        ;;
      create) touch "$state/nic:$name" ;;
      delete) rm -f "$state/nic:$name" ;;
      *) echo "unexpected: az $*" >&2; exit 1 ;;
    esac
    ;;
  "image show")
    [[ -e "$state/image:$name" ]]
    ;;
  "image create")
    touch "$state/image:$name"
    ;;
  "image delete")
    rm -f "$state/image:$name"
    ;;
  "disk show")
    [[ -e "$state/disk:$name" ]]
    ;;
  "disk create")
    touch "$state/disk:$name"
    ;;
  "disk grant-access")
    [[ -e "$state/disk:$name" ]] || exit 1
    echo "https://md.example.com/$name?sas=fake"
    ;;
  "disk revoke-access")
    [[ -e "$state/disk:$name" ]]
    ;;
  "disk delete")
    rm -f "$state/disk:$name"
    ;;
  "vm show")
    [[ -e "$state/vm:$name" ]]
    ;;
  "vm create")
    touch "$state/vm:$name" "$state/disk:$name-os"
    ;;
  "vm boot-diagnostics")
    [[ $3 == enable ]] || { echo "unexpected: az $*" >&2; exit 1; }
    ;;
  "vm delete")
    [[ ! -e "$state/fail-vm-delete" ]] || exit 1
    rm -f "$state/vm:$name"
    ;;
  *)
    echo "unexpected: az $*" >&2
    exit 1
    ;;
esac
STUB

stub azcopy <<'STUB'
echo "$*" >>"$T/azcopy.log"
[[ $1 == copy && -f $2 && $3 == https://* ]] || {
  echo "unexpected: azcopy $*" >&2
  exit 1
}
STUB

stub nix <<'STUB'
echo "$*" >>"$T/nix.log"
if [[ $1 == build && $2 == .#vhd && $3 == --out-link ]]; then
  mkdir -p "$(dirname "$4")"
  ln -sfn "$T/fake-vhd-store" "$4"
else
  echo "unexpected: nix $*" >&2
  exit 1
fi
STUB

stub ssh-keygen <<'STUB'
out=
while (($#)); do
  if [[ $1 == -f ]]; then
    out=$2
    break
  fi
  shift
done
[[ -n $out ]] || { echo "unexpected: ssh-keygen $*" >&2; exit 1; }
echo "fake-private-key" >"$out"
echo "ssh-rsa fake-public-key unused" >"$out.pub"
STUB

stub curl <<'STUB'
echo "$*" >>"$T/curl.log"
echo "198.51.100.2"
STUB

stub talosctl <<'STUB'
echo "$*" >>"$T/talosctl.log"
if [[ ${1:-} == --talosconfig ]]; then
  tc=$2
  shift 2
  case $1 in
    config)
      [[ -f $tc ]] || exit 1
      echo "$2: $3" >>"$tc"
      ;;
    version) ;;
    apply-config)
      [[ $2 == --file && -s $3 ]] || { echo "missing config $*" >&2; exit 1; }
      ;;
    bootstrap) ;;
    kubeconfig)
      [[ $2 == --force ]] || exit 1
      echo "apiVersion: v1" >"$3"
      ;;
    *) echo "unexpected: talosctl --talosconfig $tc $*" >&2; exit 1 ;;
  esac
  exit 0
fi

case $1 in
  gen)
    case $2 in
      secrets)
        [[ $3 == -o ]] || exit 1
        echo "secrets: fake" >"$4"
        ;;
      config)
        cluster=$3
        endpoint=$4
        shift 4
        out_type= out= patches=()
        while (($#)); do
          case $1 in
            --output-types) out_type=$2; shift 2 ;;
            --output) out=$2; shift 2 ;;
            --config-patch) patches+=("${2#@}"); shift 2 ;;
            --with-secrets | --kubernetes-version) shift 2 ;;
            --with-docs=* | --with-examples=* | --force) shift ;;
            *) echo "unexpected gen config flag: $1" >&2; exit 1 ;;
          esac
        done
        if [[ $out_type == talosconfig ]]; then
          echo "context: $cluster" >"$out"
        else
          {
            echo "clusterName: $cluster"
            echo "endpoint: $endpoint"
            for p in "${patches[@]}"; do
              echo "---"
              cat "$p"
            done
          } >"$out"
        fi
        ;;
      *) echo "unexpected: talosctl gen $*" >&2; exit 1 ;;
    esac
    ;;
  validate)
    cfg=
    while (($#)); do
      if [[ $1 == --config ]]; then
        cfg=$2
        break
      fi
      shift
    done
    [[ -s $cfg ]] || { echo "empty config: $cfg" >&2; exit 1; }
    ;;
  *) echo "unexpected: talosctl $*" >&2; exit 1 ;;
esac
STUB

stub kubectl <<'STUB'
echo "$*" >>"$T/kubectl.log"
shift 2 # --kubeconfig FILE
case $1 in
  get) printf 'NAME         STATUS   ROLES           AGE   VERSION\ntalos-test   Ready    control-plane   1m    v1.37.1\n' ;;
  wait) ;;
  *) echo "unexpected: kubectl $*" >&2; exit 1 ;;
esac
STUB

azt() {
  (cd "$T/repo" && env -u AZURE_TEST_VHD PATH="$T/bin:$PATH" bash scripts/azure-test.sh "$@")
}

azt_env() {
  local kv=$1
  shift
  (cd "$T/repo" && env -u AZURE_TEST_VHD PATH="$T/bin:$PATH" "$kv" bash scripts/azure-test.sh "$@")
}

clear_logs() {
  rm -f "$T/az.log" "$T/azcopy.log" "$T/nix.log" "$T/curl.log" "$T/talosctl.log" "$T/kubectl.log"
}

# 1. Argument and environment validation.
assert_fails "missing command" azt
assert_contains "$OUTPUT" "Commands:" "prints usage when command missing"
assert_fails "extra argument" azt status extra
assert_contains "$OUTPUT" "Usage:" "prints usage on extra argument"
assert_fails "invalid uppercase AZURE_TEST_NAME" azt_env AZURE_TEST_NAME=BadName status
assert_contains "$OUTPUT" "AZURE_TEST_NAME is not usable" "rejects uppercase name"
assert_fails "too-short AZURE_TEST_NAME" azt_env AZURE_TEST_NAME=x status
assert_contains "$OUTPUT" "AZURE_TEST_NAME is not usable" "rejects 1-char name"
assert_fails "env without a node" azt env
assert_contains "$OUTPUT" "no node" "env fails before up"

# 2. destroy when az group show fails must fail without printing done or deleting secrets.
mkdir -p "$T/repo/_out/azure-test/talos-test"
echo "keep-me" >"$T/repo/_out/azure-test/talos-test/secrets.yaml"
assert_fails "destroy without resource group" azt destroy
assert_contains "$OUTPUT" "not found" "destroy reports missing resource group"
assert_not_contains "$OUTPUT" "done" "destroy does not print done on missing group"
assert_eq "keep-me" "$(<"$T/repo/_out/azure-test/talos-test/secrets.yaml")" \
  "destroy without resource group keeps secrets.yaml"

# 3. destroy with existing upload disk revokes access before deleting, deletes all resources,
#    and leaves other-node's directory alone.
touch "$T/state/group:rg-nb-dev"
for res in vm:talos-test disk:talos-test-os nic:talos-test-nic vnet:talos-test-vnet \
  nsg:talos-test-nsg public-ip:talos-test-ip image:talos-test-image disk:talos-test-upload; do
  touch "$T/state/$res"
done
mkdir -p "$T/repo/_out/azure-test/other-node"
echo "other-secret" >"$T/repo/_out/azure-test/other-node/secrets.yaml"
clear_logs
out=$(azt destroy 2>&1) || fail "destroy failed: $out"
assert_contains "$out" "done" "destroy prints done"
revoke_line=$(grep -n "disk revoke-access -g rg-nb-dev -n talos-test-upload" "$T/az.log" | head -n1 | cut -d: -f1 || true)
delete_line=$(grep -n "disk delete -g rg-nb-dev -n talos-test-upload" "$T/az.log" | head -n1 | cut -d: -f1 || true)
[[ -n $revoke_line && -n $delete_line ]] || fail "destroy did not revoke and delete upload disk"
((revoke_line < delete_line)) || fail "revoke-access ($revoke_line) must precede delete ($delete_line)"
for res in vm:talos-test disk:talos-test-os nic:talos-test-nic vnet:talos-test-vnet \
  nsg:talos-test-nsg public-ip:talos-test-ip image:talos-test-image disk:talos-test-upload; do
  [[ ! -e "$T/state/$res" ]] || fail "destroy left $res behind"
done
[[ ! -e "$T/repo/_out/azure-test/talos-test" ]] || fail "destroy left node dir behind"
assert_eq "other-secret" "$(<"$T/repo/_out/azure-test/other-node/secrets.yaml")" \
  "destroy leaves other node directories untouched"

# 4. up first boot: lazily builds .#vhd, creates 8 public_rules once, generates configs with
#    all 4 inline manifests under _out/azure-test/$name, uploads & cleans upload disk, waits on -A.
clear_logs
out=$(azt up 2>&1) || fail "first up failed: $out"
assert_contains "$(<"$T/nix.log")" "build .#vhd --out-link _out/azure-test/talos-test/image" \
  "first up lazily builds .#vhd"
for rule in admin traefik keycloak tak matrix-rtc-tcp matrix-rtc-udp mediamtx-tcp mediamtx-udp mumble; do
  assert_eq 1 "$(grep -c "nsg rule create -g rg-nb-dev --nsg-name talos-test-nsg -n $rule " "$T/az.log")" \
    "rule $rule created once on first up"
done
node_dir=$T/repo/_out/azure-test/talos-test
for f in secrets.yaml base.yaml full.yaml talosconfig kubeconfig unused-key unused-key.pub; do
  [[ -s "$node_dir/$f" ]] || fail "up did not write $f"
done
[[ -f "$node_dir/bootstrapped" ]] || fail "up did not write bootstrapped"
assert_not_contains "$(<"$node_dir/base.yaml")" "KubeInlineManifestConfig" "base.yaml has no inline manifests"
assert_eq 4 "$(grep -c '^kind: KubeInlineManifestConfig$' "$node_dir/full.yaml")" \
  "full.yaml has all 4 inline manifests"
for m in cilium local-path-provisioner metrics-server runtime-class-kata; do
  assert_contains "$(<"$node_dir/full.yaml")" "name: $m" "full.yaml includes $m"
done
assert_contains "$(<"$node_dir/base.yaml")" "203.0.113.10" "base.yaml has public IP SAN"
assert_contains "$(<"$node_dir/talosconfig")" "endpoint: 203.0.113.10" "talosconfig uses public IP endpoint"
assert_contains "$(<"$node_dir/talosconfig")" "node: 10.50.0.4" "talosconfig uses private IP node"
assert_contains "$(<"$T/azcopy.log")" "copy _out/azure-test/talos-test/image/azure-amd64.vhd https://md.example.com/talos-test-upload?sas=fake" \
  "azcopy uploaded the built VHD to the upload disk SAS"
assert_contains "$(<"$T/az.log")" "disk revoke-access -g rg-nb-dev -n talos-test-upload" \
  "upload disk access revoked after copy"
[[ -e "$T/state/image:talos-test-image" ]] || fail "image was not created"
[[ ! -e "$T/state/disk:talos-test-upload" ]] || fail "upload disk was not deleted after image create"
assert_contains "$(<"$T/talosctl.log")" "apply-config" "first up applies full config"
assert_contains "$(<"$T/talosctl.log")" "bootstrap" "first up bootstraps cluster"
assert_contains "$(<"$T/kubectl.log")" "wait --for=condition=Ready pods --all -A --timeout=10s" \
  "first up waits for all pods in -A"
assert_contains "$out" "export TALOSCONFIG=$node_dir/talosconfig" "up prints TALOSCONFIG"
assert_contains "$out" "export KUBECONFIG=$node_dir/kubeconfig" "up prints KUBECONFIG"

# 5. up upload retry: leftover upload disk is revoked and deleted before creating a fresh upload disk.
rm -f "$T/state/image:talos-test-image" "$T/state/vm:talos-test" "$T/state/disk:talos-test-os"
rm -rf "$node_dir"
touch "$T/state/disk:talos-test-upload"
clear_logs
out=$(azt up 2>&1) || fail "upload retry up failed: $out"
revoke_line=$(grep -n "disk revoke-access -g rg-nb-dev -n talos-test-upload" "$T/az.log" | head -n1 | cut -d: -f1 || true)
delete_line=$(grep -n "disk delete -g rg-nb-dev -n talos-test-upload" "$T/az.log" | head -n1 | cut -d: -f1 || true)
create_line=$(grep -n "disk create -g rg-nb-dev -n talos-test-upload" "$T/az.log" | head -n1 | cut -d: -f1 || true)
[[ -n $revoke_line && -n $delete_line && -n $create_line ]] || fail "upload retry did not clean up then recreate upload disk"
((revoke_line < delete_line && delete_line < create_line)) ||
  fail "expected revoke ($revoke_line) < delete ($delete_line) < create ($create_line)"
[[ -e "$T/state/image:talos-test-image" ]] || fail "upload retry did not create image"
[[ ! -e "$T/state/disk:talos-test-upload" ]] || fail "upload retry left upload disk behind"

# 6. up second run (already bootstrapped, VM and image exist): no nix build, only admin rule updated,
#    no bootstrap, waits on -n kube-system instead of -A.
clear_logs
out=$(azt up 2>&1) || fail "second up failed: $out"
[[ ! -s "$T/nix.log" ]] || fail "second up called nix: $(<"$T/nix.log")"
assert_eq 1 "$(grep -c "nsg rule create -g rg-nb-dev --nsg-name talos-test-nsg -n admin " "$T/az.log")" \
  "second up updates admin rule"
for rule in traefik keycloak tak matrix-rtc-tcp matrix-rtc-udp mediamtx-tcp mediamtx-udp mumble; do
  assert_not_contains "$(<"$T/az.log")" "-n $rule " "second up does not recreate rule $rule"
done
assert_not_contains "$(<"$T/talosctl.log")" "apply-config" "second up does not re-apply config"
assert_not_contains "$(<"$T/talosctl.log")" "bootstrap" "second up does not re-bootstrap"
assert_contains "$(<"$T/kubectl.log")" "wait --for=condition=Ready pods --all -n kube-system --timeout=10s" \
  "second up waits on kube-system only"
assert_not_contains "$(<"$T/kubectl.log")" " --all -A " "second up does not wait on -A"

# 7. status, env, ip do not invoke nix build.
clear_logs
azt status >/dev/null || fail "status failed"
env_out=$(azt env) || fail "env failed"
assert_contains "$env_out" "export TALOSCONFIG=$node_dir/talosconfig" "env prints TALOSCONFIG"
assert_contains "$env_out" "export KUBECONFIG=$node_dir/kubeconfig" "env prints KUBECONFIG"
ip_out=$(azt ip 2>/dev/null) || fail "ip failed"
assert_eq "203.0.113.10" "$ip_out" "ip prints public IP"
[[ ! -s "$T/nix.log" ]] || fail "status/env/ip invoked nix: $(<"$T/nix.log")"

# 8. AZURE_TEST_ADMIN_CIDR validation and curl bypass.
assert_fails "0.0.0.0/0 rejected" azt_env AZURE_TEST_ADMIN_CIDR=0.0.0.0/0 up
assert_contains "$OUTPUT" "the admin network is not usable" "rejects 0.0.0.0/0"
assert_fails "bare IP without CIDR rejected" azt_env AZURE_TEST_ADMIN_CIDR=1.2.3.4 up
assert_contains "$OUTPUT" "the admin network is not usable" "rejects bare IP"
clear_logs
out=$(azt_env AZURE_TEST_ADMIN_CIDR=1.2.3.4/32 up 2>&1) || fail "up with valid AZURE_TEST_ADMIN_CIDR failed: $out"
[[ ! -s "$T/curl.log" ]] || fail "AZURE_TEST_ADMIN_CIDR still called curl: $(<"$T/curl.log")"
assert_contains "$(<"$T/az.log")" "--source-address-prefixes 1.2.3.4/32" \
  "valid AZURE_TEST_ADMIN_CIDR sets admin rule prefix"

# 9. AZURE_TEST_VHD rejects a directory before az disk create, and accepts a symlinked VHD without nix.
rm -f "$T/state/image:talos-test-image" "$T/state/vm:talos-test" "$T/state/disk:talos-test-os"
clear_logs
assert_fails "directory AZURE_TEST_VHD rejected" azt_env "AZURE_TEST_VHD=$T/fake-vhd-store" up
assert_contains "$OUTPUT" "VHD not found" "directory AZURE_TEST_VHD fails with VHD not found"
assert_not_contains "$(<"$T/az.log")" "disk create" "bad AZURE_TEST_VHD fails before az disk create"
ln -sfn "$T/fake-vhd-store/azure-amd64.vhd" "$T/prebuilt.vhd"
clear_logs
out=$(azt_env "AZURE_TEST_VHD=$T/prebuilt.vhd" up 2>&1) || fail "up with AZURE_TEST_VHD failed: $out"
[[ ! -s "$T/nix.log" ]] || fail "AZURE_TEST_VHD invoked nix: $(<"$T/nix.log")"
assert_contains "$(<"$T/azcopy.log")" "copy $T/prebuilt.vhd https://md.example.com/talos-test-upload?sas=fake" \
  "AZURE_TEST_VHD uploads the provided VHD"

# 10. destroy failing mid-way exits non-zero without deleting secrets.yaml.
touch "$T/state/fail-vm-delete"
assert_fails "destroy fails when az vm delete fails" azt destroy
rm -f "$T/state/fail-vm-delete"
assert_eq "secrets: fake" "$(<"$node_dir/secrets.yaml")" \
  "failed destroy preserves secrets.yaml"
