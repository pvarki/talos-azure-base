# Talos system extensions built into the image, named as Sidero Labs names
# them (`siderolabs/<name>`). No versions: `nix run .#lock` finds the build of
# each one made for the Talos version in versions.json.
# To add one: add its name here, run `nix run .#lock` and commit
# nix/lock.json too.
[
  # nsenter, which the Linkerd CNI plugin runs on the host.
  "siderolabs/util-linux-tools"
  # Kata Containers: a pod in its own lightweight VM (Cloud Hypervisor on
  # KVM, so the host needs nested virtualization). Pods opt in with
  # `runtimeClassName: kata`; the RuntimeClass is an add-on manifest
  # (runtimeClassKata in nix/addons.nix).
  "siderolabs/kata-containers"
]
