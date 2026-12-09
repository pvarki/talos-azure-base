source "$(dirname "$0")/lib.sh"

# scripts/vm.sh without a VM: arguments, state and the generated config.
# Booting needs KVM, so `up` itself is tested by hand (docs/local-vm-test.md).
T=_out/tmp/test_vm
rm -rf "$T"
mkdir -p _out/tmp
trap 'rm -rf "$T"' EXIT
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
assert_eq 3 "$(grep -c '^kind: KubeInlineManifestConfig$' "$T/full.yaml")" "the full config has the three add-ons"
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
