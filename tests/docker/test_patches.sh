source "$(dirname "$0")/../lib.sh"; source scripts/lib.sh
# The module's static patches plus the add-on manifests, as the module renders
# them, must be a valid Talos config for the pinned talosctl.
P=modules/talos-single-node
T=_out/tmp/test_patches
rm -rf "$T"; mkdir -p "$T"
trap 'rm -rf "$T"' EXIT

args=(); for f in $P/patches/*.yaml; do args+=(--config-patch "@$f"); done
for m in cilium local-path-provisioner metrics-server; do
  { printf 'apiVersion: v1alpha1\nkind: KubeInlineManifestConfig\nname: %s\nmanifest: |\n' "$m"
    sed 's/^/  /' "$P/manifests/$m.yaml"; } > "$T/inline-$m.yaml"
  args+=(--config-patch "@$T/inline-$m.yaml")
done
talosctl_c gen config test https://test.example:6443 --output-types controlplane \
  --kubernetes-version "$(version kubernetes)" --with-docs=false --with-examples=false \
  --output "$T/cp.yaml" "${args[@]}" >"$T/log" 2>&1 ||
  { cat "$T/log" >&2; fail "patches rejected by talosctl gen config"; }
talosctl_c validate --config "$T/cp.yaml" --mode cloud >"$T/log" 2>&1 ||
  { cat "$T/log" >&2; fail "config invalid for cloud mode"; }

# doc KIND: print the documents of that kind from the rendered config
doc() { awk -v k="kind: $1" '/^---/{d=0} $0==k{d=1} d' "$T/cp.yaml"; }

cp=$(cat "$T/cp.yaml")
assert_contains "$(doc ImageCacheConfig)" "enabled: true" "image cache enabled"
# The control-plane label stays (Talos renders it); its taint must not.
node=$(doc KubeNodeConfig)
assert_contains "$node" 'node-role.kubernetes.io/control-plane: ""' "control-plane label kept"
assert_not_contains "$node" "taints:" "control-plane taint removed"
assert_not_contains "$cp" "exclude-from-external-load-balancers" "LB exclusion label removed"
assert_not_contains "$cp" "KubeFlannelCNIConfig" "flannel removed"
assert_contains "$(doc KubeProxyConfig)" "enabled: false" "kube-proxy disabled"
assert_contains "$(doc KubeletConfig)" "serverTLSBootstrap: true" "kubelet serving certificates"
vol=$(doc UserVolumeConfig)
assert_contains "$vol" "name: local-path-provisioner" "user volume name"
assert_contains "$vol" "volumeType: directory" "user volume is a directory"
manifests=$(doc KubeInlineManifestConfig | grep -E '^name: ' | sort | tr '\n' ' ')
assert_eq "name: cilium name: local-path-provisioner name: metrics-server " "$manifests" "inline manifests"
