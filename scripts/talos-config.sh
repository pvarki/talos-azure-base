# Shared Talos machine-config generator for vm.sh and azure-test.sh.
# Source this file; it has no side effects when sourced.

# make_talos_config DIR CLUSTER_NAME ENDPOINT SAN_IP NODE_IP
make_talos_config() {
  local dir=$1 cluster_name=$2 endpoint=$3 san_ip=$4 node_ip=$5
  local module=${module:-modules/talos-single-node}
  local custom_data_max=${custom_data_max:-49152}
  local f m kubernetes patches=() manifests=()

  mkdir -p "$dir"
  chmod 700 "$dir"
  [[ -f $dir/secrets.yaml ]] || talosctl gen secrets -o "$dir/secrets.yaml" >&2

  cat >"$dir/patch-address.yaml" <<EOF
machine:
  certSANs:
    - $san_ip
---
apiVersion: v1alpha1
kind: KubeAPIServerConfig
certExtraSANs:
  - $san_ip
EOF

  for f in "$module"/patches/*.yaml; do
    [[ -f $f ]] || continue
    patches+=(--config-patch "@$f")
  done
  patches+=(--config-patch "@$dir/patch-address.yaml")

  for f in "$module"/manifests/*.yaml; do
    [[ -f $f ]] || continue
    m=$(basename "$f" .yaml)
    {
      printf 'apiVersion: v1alpha1\nkind: KubeInlineManifestConfig\nname: %s\nmanifest: |\n' "$m"
      sed 's/^/  /' "$f"
    } >"$dir/inline-$m.yaml"
    manifests+=(--config-patch "@$dir/inline-$m.yaml")
  done

  kubernetes=$(jq -er .kubernetes versions.json)
  talosctl gen config "$cluster_name" "$endpoint" \
    --with-secrets "$dir/secrets.yaml" --kubernetes-version "$kubernetes" \
    --with-docs=false --with-examples=false --force \
    --output-types controlplane --output "$dir/base.yaml" "${patches[@]}" >&2
  talosctl gen config "$cluster_name" "$endpoint" \
    --with-secrets "$dir/secrets.yaml" --kubernetes-version "$kubernetes" \
    --with-docs=false --with-examples=false --force \
    --output-types controlplane --output "$dir/full.yaml" "${patches[@]}" "${manifests[@]}" >&2
  talosctl gen config "$cluster_name" "$endpoint" \
    --with-secrets "$dir/secrets.yaml" --kubernetes-version "$kubernetes" \
    --with-docs=false --with-examples=false --force \
    --output-types talosconfig --output "$dir/talosconfig" >&2

  talosctl --talosconfig "$dir/talosconfig" config endpoint "$san_ip"
  talosctl --talosconfig "$dir/talosconfig" config node "$node_ip"
  talosctl validate --config "$dir/base.yaml" --mode cloud >&2

  if (($(stat -c %s "$dir/base.yaml") > custom_data_max)); then
    if declare -F die >/dev/null; then
      die "base.yaml is larger than $custom_data_max bytes, too large for custom data"
    else
      echo "base.yaml is larger than $custom_data_max bytes, too large for custom data" >&2
      return 1
    fi
  fi
}
