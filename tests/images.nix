# The image list of the test build (`nix build .#vhd-test`, part of
# `nix flake check`). Public and small, so the checks never depend on what
# images.nix lists. The system and add-on images are added to it as usual.
[
  "docker.io/library/nginx:1.29-alpine"
]
