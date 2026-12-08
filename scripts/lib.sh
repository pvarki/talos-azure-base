# Shared helpers. Source this file; it sets no shell options.

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# version KEY: print a value from versions.json. KEY is a dotted path,
# e.g. `version talos` or `version tools.helm`. Fails on an unknown key.
version() {
  jq -er --arg k "$1" 'getpath($k | split(".")) // empty' "$REPO_ROOT/versions.json" ||
    { echo "versions.json has no key [$1]" >&2; return 1; }
}

# _tool_c IMAGE ARGS...: run IMAGE with the repo mounted at its own path,
# as the caller's uid, with a writable /tmp as HOME.
_tool_c() {
  local image=$1 workdir=$PWD
  shift
  [[ "$workdir" == "$REPO_ROOT" || "$workdir" == "$REPO_ROOT"/* ]] || workdir=$REPO_ROOT
  docker run --rm -i \
    --user "$(id -u):$(id -g)" \
    --tmpfs /tmp -e HOME=/tmp \
    -v "$REPO_ROOT:$REPO_ROOT" -w "$workdir" \
    "$image" "$@"
}

talosctl_c() { _tool_c "ghcr.io/siderolabs/talosctl:$(version talos)" "$@"; }
helm_c() { _tool_c "$(version tools.helm)" "$@"; }
kustomize_c() { _tool_c "$(version tools.kustomize)" "$@"; }
