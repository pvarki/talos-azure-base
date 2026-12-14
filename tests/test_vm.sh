source "$(dirname "$0")/lib.sh"

# scripts/vm.sh without a VM: arguments, state and the generated config.
# Booting needs KVM, so `up` itself is tested by hand (docs/local-vm-test.md);
# the end of this file runs `up` on a VM played by stand-ins.
T=_out/tmp/test_vm
S=$PWD/_out/tmp/test_vm_stand-ins
rm -rf "$T" "$S"
mkdir -p _out/tmp
fake_qemu=
trap '[[ -z $fake_qemu ]] || kill "$fake_qemu" 2>/dev/null || true; rm -rf "$T" "$S"' EXIT
vm() { VM_DIR=$T scripts/vm.sh "$@"; }

assert_fails "no command" vm
assert_contains "$OUTPUT" "Commands:" "prints the usage"
assert_fails "unknown command" vm sideways
assert_fails "unknown option" vm up --fast
assert_contains "$OUTPUT" "--fast" "names the option"
assert_fails "memory is not a number" vm up --memory lots
assert_fails "disk without a unit" vm up --disk 60
assert_fails "option without a value" vm up --cpus
assert_fails "options on a command that takes none" vm down --memory 1024
assert_fails "env without a VM" vm env
[[ ! -e $T ]] || fail "a rejected command left files behind"

out=$(vm status 2>&1) || fail "status failed without a VM"
assert_contains "$out" "no VM" "status says there is none"
out=$(vm down 2>&1) || fail "down failed without a VM"
assert_contains "$out" "not running" "down says it is not running"

# The config the VM boots with and the one pushed before bootstrap.
vm config 2>/dev/null || fail "config generation failed"
for f in secrets.yaml base.yaml full.yaml talosconfig provision.iso cd/ovf-env.xml; do
  [[ -s $T/$f ]] || fail "config did not write $f"
done
talosctl validate --config "$T/full.yaml" --mode cloud >/dev/null || fail "full.yaml does not validate"
assert_contains "$(cat "$T/base.yaml")" "enforce: privileged" "the module's patches are in the base config"
assert_not_contains "$(cat "$T/base.yaml")" "KubeInlineManifestConfig" "the base config has no manifests"
assert_eq 4 "$(grep -c '^kind: KubeInlineManifestConfig$' "$T/full.yaml")" "the full config has the four add-on manifests"
assert_contains "$(cat "$T/full.yaml")" "127.0.0.1" "localhost is a certificate name"
data=$(sed -n 's|.*<CustomData>\(.*\)</CustomData>.*|\1|p' "$T/cd/ovf-env.xml")
assert_eq "$(base64 -w0 "$T/base.yaml")" "$data" "the custom data is the base config"
grep -q -a NSR0 "$T/provision.iso" || fail "the CD is not UDF-formatted"

# The secrets survive a second run, so a reset keeps the cluster identity.
before=$(sha256sum <"$T/secrets.yaml")
vm config 2>/dev/null || fail "second config generation failed"
assert_eq "$before" "$(sha256sum <"$T/secrets.yaml")" "secrets are kept"

out=$(vm env) || fail "env failed"
assert_contains "$out" "export KUBECONFIG=$PWD/$T/kubeconfig" "env prints an absolute kubeconfig path"
assert_contains "$out" "export TALOSCONFIG=$PWD/$T/talosconfig" "env prints an absolute talosconfig path"
out=$(vm status 2>&1)
assert_contains "$out" "no VM" "config alone is not a VM"

# A stale pid file is not a running VM.
echo 1 >"$T/qemu.pid"
out=$(vm status 2>&1)
assert_contains "$out" "no VM" "a stale pid file is ignored"

vm destroy 2>/dev/null || fail "destroy failed"
[[ ! -e $T ]] || fail "destroy left the directory"

# `up` on a new node, with QEMU, talosctl and kubectl played by stand-ins:
# once every pod is ready, it checks that the node lists each extension in
# VM_EXTENSIONS, and keeps checking on every `up` until that passes.
mkdir -p "$S/bin"
export S
stub() {
  { printf '#!%s\nset -euo pipefail\n' "$BASH"; cat; } >"$S/bin/$1"
  chmod +x "$S/bin/$1"
}
# The node: `get extensions` prints what a test node printed.
stub talosctl <<'STUB'
shift 2 # --talosconfig FILE
echo "$*" >>"$S/talosctl.log"
case $1 in
  version | apply-config | bootstrap) ;;
  kubeconfig) : >"$3" ;;
  get)
    [[ "$*" == "get extensions -o json" ]] || { echo "unexpected: talosctl $*" >&2; exit 1; }
    cat "$S/extensions.json"
    ;;
  *) echo "unexpected: talosctl $*" >&2; exit 1 ;;
esac
STUB
cat >"$S/extensions.json" <<'JSON'
{
    "metadata": {
        "created": "2026-12-12T14:19:04Z",
        "id": 0,
        "namespace": "runtime",
        "owner": "runtime.ExtensionStatusController",
        "phase": "running",
        "type": "ExtensionStatuses.runtime.talos.dev",
        "updated": "2026-12-12T14:19:04Z",
        "version": 1
    },
    "node": "127.0.0.1",
    "spec": {
        "image": "0.sqsh",
        "metadata": {
            "author": "Sidero Labs",
            "compatibility": {
                "talos": {
                    "version": ">= v1.0.0"
                }
            },
            "description": "[contrib] This system extension provides a minimal util-linux package.\n",
            "name": "util-linux-tools",
            "version": "2.42.2"
        }
    }
}
JSON
# A cluster whose node and pods are ready.
stub kubectl <<'STUB'
shift 2 # --kubeconfig FILE
case $1 in
  get) printf 'NAME     STATUS   ROLES           AGE   VERSION\nvmtest   Ready    control-plane   1m    v1.37.1\n' ;;
  wait) ;;
  *) echo "unexpected: kubectl $*" >&2; exit 1 ;;
esac
STUB
# The VM, which vm.sh knows by `-name talos-vmtest` in its command line.
cat >"$S/qemu" <<'FAKE'
trap 'kill $!; exit' TERM
sleep 300 &
wait
FAKE

vm config 2>/dev/null || fail "config generation failed"
bash "$S/qemu" -name talos-vmtest &
fake_qemu=$!
echo "$fake_qemu" >"$T/qemu.pid"
up() { PATH=$S/bin:$PATH VM_FIRMWARE=$S VM_EXTENSIONS=$1 vm up; }

assert_fails "up without VM_EXTENSIONS" env -u VM_EXTENSIONS PATH="$S/bin:$PATH" \
  VM_DIR="$T" VM_FIRMWARE="$S" scripts/vm.sh up
assert_contains "$OUTPUT" "VM_EXTENSIONS" "names the variable"

# A node as make_node leaves it: not bootstrapped, its extensions unchecked.
new_node() {
  rm -f "$T/bootstrapped"
  : >"$T/extensions-unchecked"
  : >"$S/talosctl.log"
}

new_node
out=$(up util-linux-tools 2>&1) || fail "up failed on a node with every extension: $out"
assert_contains "$(<"$S/talosctl.log")" "get extensions -o json" "up asks the node for its extensions"
assert_contains "$out" "vm: extensions present: util-linux-tools" "and says which it found"

# Once the check has passed, a node started again may come from an older
# image, so it is not checked again.
: >"$S/talosctl.log"
out=$(up not-there 2>&1) || fail "up checked a node whose check had passed: $out"
assert_not_contains "$(<"$S/talosctl.log")" "get extensions" "a node that passed is not asked again"

# util-linux is missing even though util-linux-tools, which starts with it, is
# there.
new_node
assert_fails "an extension the node lacks" up "util-linux-tools util-linux"
assert_contains "$OUTPUT" "extension(s) util-linux;" "names the missing one, and only it"
assert_not_contains "$OUTPUT" "vm: ready" "a failed check is not followed by ready"

# Until the check passes, every `up` checks again, also on a node that is
# already bootstrapped.
: >"$S/talosctl.log"
assert_fails "up again after a failed check" up "util-linux-tools util-linux"
assert_contains "$OUTPUT" "extension(s) util-linux;" "the check fails again"
assert_not_contains "$(<"$S/talosctl.log")" "bootstrap" "the rerun is the started-again path"
out=$(up util-linux-tools 2>&1) || fail "up failed once the node had every extension: $out"
assert_contains "$out" "vm: extensions present: util-linux-tools" "the check passes on a later up"
: >"$S/talosctl.log"
out=$(up not-there 2>&1) || fail "up checked again after the check had passed: $out"
assert_not_contains "$(<"$S/talosctl.log")" "get extensions" "and is not run after that"

vm destroy 2>/dev/null || fail "destroy of the stand-in VM failed"
wait "$fake_qemu" 2>/dev/null || true
fake_qemu=
