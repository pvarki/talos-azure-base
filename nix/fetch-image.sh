# Usage: bash fetch-image.sh REF OUT [ARCH]   (talosctl on PATH)
# Downloads one container image into OUT in the layout of the
# Talos image cache. REF carries the digest to fetch, so the result depends
# only on REF, on the talosctl that writes it and on the flags below. The Nix
# build and `nix run .#lock` both run this, and the lock records the hash of
# what it produced and the Talos version. After changing the flags, run
# `nix run .#lock -- --refresh`.
#
# Cosign signatures are left out. They can be added to a registry later, which
# would change the result for the same REF; nothing here verifies them.
set -euo pipefail
talosctl images cache-create --layout flat --platform linux/"${3:-amd64}" \
  --cosign-signatures=false --image-cache-path "$2" --images "$1"
