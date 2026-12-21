# Usage: bash fetch-extension.sh IMAGE@DIGEST OUT [ARCH]   (crane on PATH)
# Downloads a Talos system extension into OUT as an OCI image
# layout, which the imager reads from a profile's `ociPath`. The blobs are the
# registry's own, so they match the digest; crane writes only index.json and
# oci-layout. Run by the Nix build and by `nix run .#lock`, like
# fetch-image.sh.
set -euo pipefail
crane pull --platform linux/"${3:-amd64}" --format oci "$1" "$2"
