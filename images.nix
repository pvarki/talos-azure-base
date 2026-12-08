# Container images baked into the base image.
# Write each reference exactly as the workload does, with registry and tag.
# After changing this list, run `nix run .#lock` and commit nix/lock.json too.
[
  "docker.io/library/nginx:1.29-alpine"
]
