source "$(dirname "$0")/lib.sh"
# What the committed add-on manifests must say. That they are what
# nix/addons.nix renders to is checked by `nix flake check` (manifests).
M=modules/talos-single-node/manifests

c=$(cat $M/cilium.yaml)
assert_contains "$c" "kube-proxy-replacement" "cilium replaces kube-proxy"
assert_contains "$c" "nodeipam" "node IPAM is the default LB IPAM"
assert_contains "$c" 'cni-exclusive: "false"' "cilium leaves /etc/cni/net.d to linkerd-cni"
assert_contains "$c" 'bpf-lb-sock-hostns-only: "true"' "socket LB stays in the host namespace for Linkerd"
assert_contains "$c" "localhost" "KubePrism host"
assert_contains "$c" "7445" "KubePrism port"
assert_not_contains "$c" "hubble-relay" "hubble is off"
assert_not_contains "$c" "SYS_MODULE" "SYS_MODULE dropped"
# one node, so one operator (its pod anti-affinity would strand a second)
ops=$(awk '/^kind: Deployment$/{d=1} /^---/{d=0} d && /^  name: /{n=$2} d && n=="cilium-operator" && /^  replicas:/{print $2}' $M/cilium.yaml)
assert_eq "1" "$ops" "cilium-operator replicas"
# The agent mounts optional clustermesh secrets by key name (`- key: tls.key`)
# on every render, so look for data entries and objects, not bare key names.
for needle in "tls.key:" "ca.key:" "BEGIN CERTIFICATE" "PRIVATE KEY"; do
  assert_not_contains "$c" "$needle" "no key material in cilium.yaml"
done
! grep -qx "kind: Secret" $M/cilium.yaml || fail "cilium.yaml renders a Secret"

l=$(cat $M/local-path-provisioner.yaml)
assert_contains "$l" "/var/mnt/local-path-provisioner" "provisioner path"
assert_contains "$l" 'storageclass.kubernetes.io/is-default-class: "true"' "default class"
assert_contains "$l" "pod-security.kubernetes.io/enforce: privileged" "namespace label"
assert_contains "$l" "name: local-path" "storage class name"
assert_contains "$l" "image: docker.io/library/busybox:$(jq -er .busybox versions.json)" "helper image pinned from versions.json"

m=$(cat $M/metrics-server.yaml)
assert_contains "$m" "kubelet-serving-cert-approver" "approver included"
assert_not_contains "$m" "kubelet-insecure-tls" "kubelet is verified"
