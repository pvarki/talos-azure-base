#!/usr/bin/env bash
# Usage: scripts/image-list.sh [--images FILE] [--k8s-bundle-file FILE]
# Prints every image to pre-load into the image cache, one per line, sorted
# and unique: the entries of images.yaml, the Talos Kubernetes system images
# (minus flannel and kube-proxy, which Cilium replaces) and every image in
# the add-on manifests. Fails, naming the entry, if any reference lacks a
# registry host or a tag/digest.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

images=$REPO_ROOT/images.yaml
bundle=
while (($#)); do
  case $1 in
    --images) images=$2; shift 2 ;;
    --k8s-bundle-file) bundle=$2; shift 2 ;;
    *) echo "unknown argument [$1]" >&2; exit 2 ;;
  esac
done

[[ -r "$images" ]] || { echo "cannot read image list [$images]" >&2; exit 1; }

# images.yaml is a flat `images:` list of `- ref` lines; no YAML library.
user_images() {
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^[[:space:]]*(#.*)?$ ]] && continue
    [[ "$line" =~ ^images:[[:space:]]*(\[\])?[[:space:]]*$ ]] && continue
    if [[ "$line" =~ ^[[:space:]]*-[[:space:]]*[\"\']?([^\"\'[:space:]]+)[\"\']?[[:space:]]*$ ]]; then
      echo "${BASH_REMATCH[1]}"
    else
      echo "$images: unexpected line [$line]" >&2
      return 1
    fi
  done <"$images"
}

system_images() {
  if [[ -n "$bundle" ]]; then
    cat "$bundle"
  else
    talosctl_c images k8s-bundle --k8s-version "$(version kubernetes)"
  fi | grep -vE '/(flannel|kube-proxy):'
}

# Separate assignments, so set -e sees each source's exit status.
user=$(user_images)
system=$(system_images)
addons=$(manifest_images "$REPO_ROOT"/modules/talos-single-node/manifests/*.yaml)
list=$(printf '%s\n' "$user" "$system" "$addons" | sed '/^$/d')

bad=$(grep -vE "$IMAGE_REF_RE" <<<"$list" || true)
if [[ -n "$bad" ]]; then
  while IFS= read -r ref; do
    echo "image reference needs a registry and a tag or digest: [$ref]" >&2
  done <<<"$bad"
  exit 1
fi

sort -u <<<"$list"
