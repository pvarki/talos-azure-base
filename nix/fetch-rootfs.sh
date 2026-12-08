# Usage: bash fetch-rootfs.sh IMAGE@DIGEST OUT   (crane and tar on PATH)
# Unpacks the root filesystem of a container image (linux/amd64) into OUT.
# Run by the Nix build and by `nix run .#lock`, like fetch-image.sh.
set -euo pipefail
mkdir -p "$2"
crane export --platform linux/amd64 "$1" - | tar -x -C "$2" --no-same-owner
chmod -R u+rwX "$2"
