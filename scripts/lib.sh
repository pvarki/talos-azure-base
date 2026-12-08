# Shared helpers. Source this file; it sets no shell options.

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# version KEY: print a value from versions.json. KEY is a dotted path,
# e.g. `version talos` or `version tools.helm`. Fails on an unknown key.
version() {
  jq -er --arg k "$1" 'getpath($k | split(".")) // empty' "$REPO_ROOT/versions.json" ||
    { echo "versions.json has no key [$1]" >&2; return 1; }
}

# _tool_c IMAGE ARGS...: run IMAGE with the repo mounted at its own path,
# as the caller's uid, with a writable /tmp as HOME. Extra `docker run`
# arguments (e.g. a read-only mount) can be set in the TOOL_RUN_ARGS array.
# /tmp is a tmpfs, unless TOOL_TMP names a directory to mount there instead.
_tool_c() {
  local image=$1 workdir=$PWD tmp=(--tmpfs /tmp)
  shift
  [[ "$workdir" == "$REPO_ROOT" || "$workdir" == "$REPO_ROOT"/* ]] || workdir=$REPO_ROOT
  [[ -z "${TOOL_TMP:-}" ]] || tmp=(-v "$TOOL_TMP:/tmp")
  docker run --rm -i \
    --user "$(id -u):$(id -g)" \
    "${tmp[@]}" -e HOME=/tmp \
    -v "$REPO_ROOT:$REPO_ROOT" -w "$workdir" \
    ${TOOL_RUN_ARGS[@]+"${TOOL_RUN_ARGS[@]}"} \
    "$image" "$@"
}

# A fully qualified image reference: a registry host, then a tag, a digest,
# or both (`repo:tag@sha256:...`). The image cache looks images up this way.
IMAGE_REF_RE='^[a-z0-9.-]+\.[a-z]{2,}(:[0-9]+)?/[^:@]+(:[^:@/]+(@sha256:[a-f0-9]{64})?|@sha256:[a-f0-9]{64})$'

# manifest_images FILE...: print the image of every `image:` line, unquoted.
manifest_images() {
  grep -hE '^\s*-?\s*image:' "$@" | sed -E 's/.*image:\s*"?([^"]+)"?\s*$/\1/'
}

talosctl_c() { _tool_c "ghcr.io/siderolabs/talosctl:$(version talos)" "$@"; }
helm_c() { _tool_c "$(version tools.helm)" "$@"; }
kustomize_c() { _tool_c "$(version tools.kustomize)" "$@"; }

# image_cache_create CACHE: build the OCI image cache at CACHE from the image
# list on stdin. cache-create stages the whole cache in /tmp before writing
# CACHE, so /tmp is a directory on disk under _out/ rather than a tmpfs in
# RAM. The directory is removed afterwards, whether or not the build worked.
image_cache_create() {
  local tmp=$REPO_ROOT/_out/tmp/image-cache-create rc=0
  rm -rf "$tmp"
  mkdir -p "$tmp"
  TOOL_TMP=$tmp talosctl_c images cache-create --image-cache-path "$1" --images=- || rc=$?
  rm -rf "$tmp"
  return "$rc"
}
