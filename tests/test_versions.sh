source "$(dirname "$0")/lib.sh"; source scripts/lib.sh

assert_eq "v1.14.7" "$(version talos)" "talos pin"
assert_eq "v1.37.1" "$(version kubernetes)" "kubernetes pin"
assert_eq "1.20.5" "$(version cilium)" "cilium pin"
assert_eq "v0.0.38" "$(version local_path_provisioner)" "local-path pin"
[[ "$(version image_version)" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "image_version must be three numbers"
for k in busybox metrics_server kubelet_serving_cert_approver tools.helm tools.kustomize; do
  [[ -n "$(version "$k")" ]] || fail "$k is not pinned"
done
for k in tools.helm tools.kustomize; do
  [[ "$(version "$k")" != *:latest ]] || fail "$k must not be :latest"
done
assert_fails "unknown key must fail" version nope
