source "$(dirname "$0")/lib.sh"

version() { jq -er --arg k "$1" '.[$k] // empty' versions.json; }

assert_eq "v1.14.7" "$(version talos)" "talos pin"
assert_eq "v1.37.1" "$(version kubernetes)" "kubernetes pin"
assert_eq "1.20.5" "$(version cilium)" "cilium pin"
assert_eq "v0.0.38" "$(version local_path_provisioner)" "local-path pin"
[[ "$(version image_version)" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "image_version must be three numbers"
for k in busybox metrics_server kubelet_serving_cert_approver; do
  [[ -n "$(version "$k")" ]] || fail "$k is not pinned"
done
