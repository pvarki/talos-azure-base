# Usage: bash fetch-image.sh REF OUT   (talosctl on PATH)
# Downloads one container image (linux/amd64) into OUT in the layout of the
# Talos image cache. REF carries the digest to fetch, so the result depends
# only on REF: the Nix build and `nix run .#lock` both run this, and the lock
# records the hash of what it produced.
#
# Cosign signatures are left out. They can be added to a registry later, which
# would change the result for the same REF; nothing here verifies them.
set -euo pipefail
talosctl images cache-create --layout flat --platform linux/amd64 \
  --cosign-signatures=false --image-cache-path "$2" --images "$1"
