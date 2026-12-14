# talos-azure-base

This repo builds a [Talos Linux](https://www.talos.dev) disk image for Azure
with a list of container images already loaded into it, and publishes it to an
Azure Compute Gallery from GitHub Actions. It also ships a Terraform module,
`modules/talos-single-node`, that turns a VM created from that image into a
single-node Kubernetes cluster and returns a kubeconfig. The cluster offers
what a k3s VM offers the platform: `LoadBalancer` services on the node's
address, a default `local-path` storage class and metrics-server.

> **Nothing here has run in Azure or on GitHub yet.** The image build and its
> checks run locally, and the image has been booted and turned into a cluster
> in a local QEMU VM ([docs/local-vm-test.md](docs/local-vm-test.md)). Booting
> it in Azure, publishing it, the module and the two workflows have only been
> checked offline. See
> [Not yet verified in Azure](#11-not-yet-verified-in-azure) for the checklist
> that proves them.

Talos terms used below:

- **Machine config**: the YAML documents that describe a Talos node
  completely. Talos has no shell, SSH or cloud-init; the machine config is the
  only way to configure it.
- **Image cache**: a partition (`IMAGECACHE`) in the disk image that holds
  container images. When a pod asks for an image that is in the cache, Talos
  serves it locally instead of pulling it from the registry.
- **Bootstrap**: the one-time call that starts etcd and the Kubernetes control
  plane on a configured node. The module makes it for you.
- **`registryd`**: the Talos service that serves images from the image
  cache. Its log (`talosctl logs registryd`) shows cache hits and misses.
- **`talosctl`**: the Talos CLI. `nix develop` puts the version in
  `versions.json` (`talos`) on your `PATH`, for the checks in section 11.

## Contents

1. [What this is](#talos-azure-base)
2. [Add an image](#2-add-an-image)
3. [Build locally](#3-build-locally)
4. [Versions and releases](#4-versions-and-releases)
5. [One-time Azure setup](#5-one-time-azure-setup)
6. [Use the module](#6-use-the-module)
7. [What the cluster gives you](#7-what-the-cluster-gives-you)
8. [Pod security](#8-pod-security)
9. [Deploy the platform](#9-deploy-the-platform)
10. [Replacing and changing](#10-replacing-and-changing)
11. [Not yet verified in Azure](#11-not-yet-verified-in-azure)

## 2. Add an image

Add one line to `images.nix`, run `nix run .#lock`, and open a pull request
with both `images.nix` and `nix/lock.json`:

```nix
[
  "docker.io/library/nginx:1.29-alpine"
  "registry.example.com/team/app:1.4.2"
]
```

Reference rules:

- Write each reference exactly as the workload's pod spec writes it, with the
  registry host spelled out and a tag, a digest, or both
  (`repo:tag@sha256:...`). The cache is looked up by registry, repository and
  tag or digest, so `nginx:1.29-alpine` and `docker.io/library/nginx:1.29-alpine`
  are different entries, and only the second is accepted.
- The build refuses an entry with no registry host or no tag/digest, and names
  it.
- A wrong or missing entry costs only a network pull at runtime. It never
  breaks boot.

You do not list the Kubernetes system images or the images of the cluster
add-ons (Cilium, local-path-provisioner, metrics-server). The build adds them
itself: the system images from `talosctl images k8s-bundle` (minus flannel and
kube-proxy, which this cluster does not run) and the add-on images from the
rendered manifests. A build writes the assembled list to `result/images.txt`.

### The lock file

`nix/lock.json` records, for every image, the digest its tag stood for when it
was locked and the hash of the download. That is what lets Nix cache each
image separately: an image is downloaded once and reused by every later build
until its lock entry changes, and changing one line of `images.nix` downloads
one image.

`nix run .#lock` brings the lock in step with `images.nix`, `extensions.nix`,
`versions.json` and `nix/addons.nix`. It resolves and downloads only what is
new, leaves the other entries alone, drops entries nothing uses any more, and
adds what it downloaded to the Nix store, so the build that follows does not
download it again. It also links the downloads from `_out/downloads`, which
keeps `nix store gc` from deleting them; remove that link to let them go. A
build stops and says so if an image is not locked, or if the lock no longer
matches `extensions.nix`, `versions.json` or the add-ons.

Three consequences:

- **A tag is pinned when it is locked.** If `app:1.4` is pushed again
  upstream, the image keeps the content it was locked with. `nix run .#lock --
  --refresh` looks every tag up again and takes what it stands for now.
- **A new Talos version downloads every image again.** `talosctl` writes the
  downloads in the layout its Talos version reads, so each lock entry belongs
  to one Talos version. After changing `talos`, `nix run .#lock` fetches them
  all again, at the digests already recorded.
- **Cosign signatures are not cached.** They can be added to a registry after
  the image, so the same image would no longer hash the same. Nothing in this
  cluster verifies image signatures; if you turn that on, the signatures are
  fetched from the registry.

Pull-request CI (`nix flake check`) checks the format of every reference in
`images.nix` and that the lock covers it, but it builds a fixed public test
list (`tests/images.nix`), not `images.nix`. The real list is downloaded only
by the publish workflow, so an image that needs credentials CI lacks shows up
when you publish. `nix run .#lock` has already downloaded every image once on
your machine, so an image that does not exist is caught there.

### Private registries

`nix run .#lock` runs outside the build sandbox with your own Docker
credentials (`~/.docker/config.json`, or `$DOCKER_CONFIG`; credential helpers
work). What it downloads goes into your Nix store, so a build on the same
machine needs no credentials, for as long as the downloads stay in the store
(`_out/downloads` keeps them there).

A build on a machine that has not locked the image (CI, a colleague) downloads
it inside the Nix sandbox, which sees no credentials unless the machine
provides them in one fixed place:

1. Put a Docker `config.json` with plain `auths` entries (no credential
   helper) at `/etc/nix/talos-azure-base/registry-auth/config.json`, readable
   by the Nix build users.
2. Add `extra-sandbox-paths = /etc/nix/talos-azure-base/registry-auth` to
   `/etc/nix/nix.conf` and restart the Nix daemon.

Nothing from that file ends up in the image: only the download steps read it,
and Nix accepts their output only if it hashes to what the lock says. A config
that uses a credential helper is refused with a message, because the sandbox
cannot run one.

Know what that setting does: every Nix build on the machine can then read the
file, so anyone who may use its Nix daemon can read the credentials. That is
fine on a CI runner that is thrown away after the job. Do not set it up on a
shared workstation or a long-lived shared runner; lock on your own machine
instead, or use a binary cache.
`.github/workflows/publish.yml` has a commented example for CI. **This path
has not been tried** (it needs root on the build machine); it is on the list
in section 11.

A Nix binary cache that holds the image downloads avoids all of this: a
machine that can read the cache never contacts the registry. Such a cache
holds the private images' layers, so it must be as private as the registry.

### System extensions

Talos has no package manager: a program that Talos itself lacks reaches the
host as a system extension, built into the image. The image has two:

- `siderolabs/util-linux-tools`, for `/usr/local/bin/nsenter`, which Linkerd's
  CNI plugin runs on the host (section 8).
- `siderolabs/kata-containers`, a sandboxed container runtime: Kata runs
  each pod in its own lightweight VM with its own kernel. A pod opts in with
  `runtimeClassName: kata` (the module creates that RuntimeClass, an add-on
  manifest rendered from `nix/addons.nix`); every other pod keeps the
  default runtime. The VM (Cloud Hypervisor) runs on KVM, so the node needs nested
  virtualization: an Azure size that offers it (the example's
  `Standard_D4s_v5` does) and a VM without Trusted Launch (the image is
  Gen2 without it). An idle Kata pod costs about 170 MiB of node memory
  beyond its containers and starts about 2 s slower than a normal one; the
  RuntimeClass declares 200 MiB and 250m CPU of overhead so the scheduler
  counts it. Linkerd's CNI plugin cannot mesh Kata pods: Kata moves the
  pod's packets to its VM below the iptables rules the plugin writes, so
  the pod fails Linkerd's network check and never starts. Run Kata pods
  unmeshed (`linkerd.io/inject: disabled`) while Linkerd runs in CNI mode.

`extensions.nix` lists them by name:

```nix
[
  "siderolabs/util-linux-tools"
  "siderolabs/kata-containers"
]
```

To add one, add its name as Sidero Labs writes it, run `nix run .#lock`, and
open a pull request with both `extensions.nix` and `nix/lock.json`. Only the
official extensions of
[siderolabs/extensions](https://github.com/siderolabs/extensions) can be
added: the build refuses a name that is not `siderolabs/<name>`. Some need
more than the name: an extension that brings a kernel module needs the module
loaded with `machine.kernel.modules`, and one that runs a service needs an
`ExtensionServiceConfig`, each added as a machine config patch in
`modules/talos-single-node/patches/`.

There is no version to pick. Each Talos release publishes a build of every
extension made for it, listed in the image
`ghcr.io/siderolabs/extensions:<talos version>`. `nix run .#lock` looks each
name up there for the `talos` version in `versions.json`, and records the
image, its digest and the hash of the download in `nix/lock.json`. A name
that release does not have stops it with an error. After a Talos version
change it looks them all up again. A build and `nix flake check` stop if the
lock and `extensions.nix` disagree.

`result/extensions.txt` lists the extensions of a build, and
`talosctl get extensions` those of a node. `nix run .#vm -- up` checks that a
new local test node has every one. Like the rest of the image, a new
extension reaches a cluster only with a new VM (section 10).

## 3. Build locally

Prerequisites: Linux on x86-64 and [Nix](https://nixos.org) with flakes
enabled. Nothing else: no Docker, no root. Nix brings every tool, pinned by
`flake.lock`, and the Talos tools pinned by `versions.json`.

```sh
nix build .#vhd
```

What lands in `result/` (a link into the Nix store):

| Path | What it is |
|---|---|
| `result/azure-amd64.vhd` | The disk image: a fixed VHD, ready to upload. Sparse on disk. |
| `result/images.txt` | Every image that went into the cache, one per line. |
| `result/extensions.txt` | The system extensions built in, one `image:tag@digest` per line. |

The build is a chain of Nix derivations, each cached on its own:

1. One download per container image and per system extension, and one for
   each tool and add-on source, pinned in `nix/lock.json`.
2. The add-on manifests, rendered with helm and kustomize from
   `nix/addons.nix`.
3. The image cache: the downloads merged into the layout the Talos imager
   reads.
4. The disk image, with the system extensions built in. The imager runs from
   its own root filesystem in a
   [bubblewrap](https://github.com/containers/bubblewrap) container inside
   the Nix sandbox, with no network.
5. The VHD: decompressed and checked. It must be a fixed VHD with a virtual
   size that is a multiple of 1 MiB, and its `IMAGECACHE` partition must hold
   exactly the files that were downloaded, byte for byte. This step also
   refuses to run unless the lock and the committed manifests are in step
   with their sources.
   `scripts/check-vhd.sh` and `scripts/check-image-cache.sh` are those two
   checks.

Change the image list and only the new download, the cache and the disk image
are rebuilt. Change a README and nothing is.

Measured sizes and times (on a workstation; the downloads were already in the
store, as they are after `nix run .#lock`):

| List | VHD virtual size | IMAGECACHE partition | Peak disk use while building | Time |
|---|---|---|---|---|
| Default (16 images, nginx example) | 11955 MiB | 762 MiB | not measured | about 50 s |
| About 5.3 GB of public images | 16489 MiB | 5296 MiB | 33 GB | 193 s, after 161 s of downloads |

The peak is everything the build adds to the disk at its worst moment: the
downloaded images, the image cache built from them and the imager's working
files. About 21 GB of that stays in the Nix store afterwards, until
`nix store gc`. It was measured on a file system that compresses (btrfs with
zstd), so allow somewhat more elsewhere. The Docker-based build this replaced
peaked at 17.4 GB; keeping every image as its own cached download is what the
difference pays for. CI removes a fixed set of preinstalled directories from the
runner, then fails early if less than 35 GB is free for a publish, or
15 GB for the pull-request build of the test list.

On Ubuntu 24.04 and later, AppArmor denies unprivileged user namespaces by
default, and bubblewrap then fails inside the Nix sandbox. Allow them with
`sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`; both
workflows do this.

Commands. `Taskfile.yml` gives each one a short name for
[Task](https://taskfile.dev), and `task --list` shows them. The tasks only
call the Nix commands, so Task is optional (`nix develop` has it):

| Command | Task | What it does |
|---|---|---|
| `nix build .#vhd` | `task build` | Builds the image from `images.nix`. |
| `nix flake check` | `task check` | Everything that can be checked offline: the script tests, the machine config patches against the pinned `talosctl`, the committed manifests and the lock file being in step with their sources, the profile the image is built from against the imager's own, and a whole image built from `tests/images.nix`. |
| `nix run .#lock` | `task lock` | Updates `nix/lock.json` and links the downloads from `_out/downloads`. `-- --refresh` re-resolves every entry. Images download 8 at a time; `-- --jobs N` changes that. |
| `nix run .#render` | `task render` | Writes the rendered add-on manifests into the module. |
| `nix run .#test-tf` | `task test:tf` | `fmt`, `validate` and the module tests, under both `terraform` and `tofu`. Not part of `nix flake check`, because Terraform downloads providers. |
| `nix run .#publish -- vX.Y.Z` | `task publish -- vX.Y.Z` | Builds the image if needed and publishes it. Normally CI does this; see section 4. |
| `nix run .#vm -- up` | `task vm:up` | Runs the built image as a single-node cluster in a local QEMU VM, with no Azure. Also `down`, `reset`, `destroy`, `status` and `env`; see [docs/local-vm-test.md](docs/local-vm-test.md). |
| `nix develop` | | A shell with `talosctl`, `helm`, `kustomize`, `terraform`, `tofu`, `az`, `azcopy` and `task`. `tests/run.sh` runs the script tests in it directly. |

Where things are:

| Path | What it holds |
|---|---|
| `images.nix` | The images to pre-load. |
| `extensions.nix` | The system extensions to build in. |
| `versions.json` | Every version. Terraform reads it too, which is why it is JSON. |
| `nix/addons.nix` | The add-on settings: Cilium's Helm values and the kustomize patches. |
| `nix/lock.json` | Digests and hashes of every download. Written by `nix run .#lock`. |
| `nix/image.nix`, `nix/manifests.nix`, `nix/sources.nix`, `nix/checks.nix` | The build. |
| `flake.nix` | Wires the above into packages, commands and checks. |
| `scripts/vm.sh` | The local test VM behind `nix run .#vm`. |
| `Taskfile.yml` | Short task names for the commands. |

## 4. Versions and releases

`versions.json` is the one place every version lives. The build and the module
both read it:

```json
{
  "image_version": "0.1.0",
  "talos": "v1.14.7",
  "kubernetes": "v1.37.1",
  "cilium": "1.20.5",
  "local_path_provisioner": "v0.0.38",
  ...
}
```

The versions of the tools that only the build uses (helm, kustomize and the
rest) are pinned by `flake.lock`; `nix flake update` moves them.

To release:

1. Set `image_version` in `versions.json` to the new version, `X.Y.Z` (three
   numbers; gallery versions allow nothing else).
2. If you changed any other version in `versions.json`, or anything in
   `nix/addons.nix`, run `nix run .#lock` and then `nix run .#render`, and
   commit `nix/lock.json` and the regenerated files in
   `modules/talos-single-node/manifests/`. `nix build .#vhd` and
   `nix flake check` both stop if the lock or the committed manifests are
   out of step with `versions.json` and `nix/addons.nix`.
   After a change of `talos`, also run `nix flake check`. Its `profile`
   check compares the profile the image is built from (`imagerProfile` in
   `nix/image.nix`, a copy of the imager's own `azure` profile) with the new
   imager's, and fails with the difference, such as a new boot loader, disk
   format, disk size or input path. Bring `imagerProfile` in step before you
   release; the build itself does not run this check.
3. Merge, then tag the commit and push the tag:

   ```sh
   git tag vX.Y.Z
   git push origin vX.Y.Z
   ```

The tag starts `.github/workflows/publish.yml`, which builds the image from
`images.nix` and publishes gallery image version `X.Y.Z`, uploaded as blob
`talos-azure-base-X.Y.Z.vhd`. The publish step refuses a tag that does not
equal `image_version`, and refuses a version that already exists in the
gallery, before uploading anything. A manual run of the workflow
(`workflow_dispatch`, input `version`) publishes the same way.

**One tag covers the image and the module.** The module at tag `vX.Y.Z`
outputs `image_version = "X.Y.Z"`, and its add-on manifests reference exactly
the images baked into that image version. A pipeline picks one thing, the
module ref, and the image follows. To pin a deployment, pin the ref. To follow
the latest, move to the newest tag of this repo.

To publish from your own machine instead of CI, run `nix develop` (for `az`
and `azcopy`), log in with `az login`, set `AZURE_RESOURCE_GROUP`,
`AZURE_STORAGE_ACCOUNT`, `AZURE_STORAGE_CONTAINER`, `AZURE_GALLERY_NAME`,
`AZURE_IMAGE_DEFINITION` and `AZURE_LOCATION`, then run
`nix run .#publish -- vX.Y.Z`. With `--dry-run` before the version it builds
the image and prints the `az` and `azcopy` commands without running them.

### CI and caching

Neither workflow uses a Nix binary cache yet, so every CI run downloads its
images again, as it did before. Locally the Nix store is the cache. To get the
same in CI, point both workflows at a binary cache you run or rent; the
image downloads and the compressed disk image (`nix build .#image`) are the
paths worth keeping. The decompressed VHD is cheap to rebuild and large.

## 5. One-time Azure setup

Publishing needs a storage account, a Compute Gallery with one image
definition, and an identity that GitHub Actions logs in as with OIDC (no stored
secret). `infra/image-publishing` creates them. Apply it once, by hand:

1. Read [`infra/image-publishing/README.md`](infra/image-publishing/README.md).
   It lists the variables and what each resource is for.
2. Decide the image definition's `image_publisher`, `image_offer` and
   `image_sku` first. They cannot change after the apply without recreating
   the definition.
3. Set `github_repository` to `org/repo` with the repository's exact casing.
   The federated credential matches it exactly.
4. Log in with `az login` as someone who can create role assignments.
   Check `az account show` names the subscription you intend, then name it for
   the `azurerm` provider, which needs the subscription given explicitly; this
   also makes sure the apply lands where you expect:
   `export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)`.
   Then run `terraform init && terraform apply` in that directory.
5. In GitHub, create an environment named `publish` and copy the Terraform
   outputs into its variables. The table mapping each output to its variable
   is in the infra README.
6. In that environment's deployment protection rules, allow only tags matching
   `v*`. Otherwise a manual run from any branch gets the Azure identity.

Keep the output `gallery_image_definition_id`. Deployments need it to build
the VM's image ID (section 6).

## 6. Use the module

The pipeline owns the VM, network, DNS and firewall. The module takes the
VM's addresses and returns a kubeconfig. It uses the `siderolabs/talos`
provider (`~> 0.12.0`) and works under Terraform and OpenTofu (`>= 1.7`).

How configuration reaches the node, in two steps:

1. The module renders the base machine config (cluster secrets, endpoint and
   every patch except the add-on manifests) and outputs it as `custom_data`.
   The pipeline sets it on the VM. The node configures itself on first boot,
   and from then on the Talos API on port 50000 accepts only clients holding
   the cluster's certificate. The VM is never reachable unconfigured.
2. The module pushes the full config, with the Cilium, local-path-provisioner,
   metrics-server and Kata RuntimeClass manifests, over the authenticated Talos
   API, bootstraps the node, fetches the kubeconfig and waits for the cluster
   to be healthy.

A minimal call, with the VM it configures:

```hcl
module "talos" {
  source = "git::https://github.com/<org>/<repo>.git//modules/talos-single-node?ref=vX.Y.Z"

  cluster_name     = "platform"
  cluster_endpoint = "https://${azurerm_public_ip.node.ip_address}:6443" # or a DNS name you create
  node             = azurerm_public_ip.node.ip_address
  node_internal_ip = "10.0.1.10" # static private IP of the NIC
  vm_id            = azurerm_linux_virtual_machine.node.id
  cert_sans        = [azurerm_public_ip.node.ip_address]
}

resource "azurerm_linux_virtual_machine" "node" {
  # ... name, size, network interface, OS disk ...

  # The image version that matches this module ref.
  source_image_id = "${var.gallery_image_definition_id}/versions/${module.talos.image_version}"
  custom_data     = module.talos.custom_data

  # Talos runs no Azure guest agent and has no SSH. Azure still requires an
  # admin key; generate one and never use it.
  provision_vm_agent         = false
  allow_extension_operations = false
  admin_username             = "talos"
  admin_ssh_key {
    username   = "talos"
    public_key = tls_private_key.unused.public_key_openssh
  }

  lifecycle {
    ignore_changes = [custom_data]
  }
}
```

[`examples/azure-vm`](examples/azure-vm) is a complete root with network,
security group, public IP and VM. Use it as the reference for wiring a real
pipeline; its [README](examples/azure-vm/README.md) shows how to get the
kubeconfig and talosconfig out.

**Set `ignore_changes = [custom_data]` on the VM.** `azurerm` replaces a VM
whenever its custom data changes, and Talos reads custom data only on first
boot. Without `ignore_changes`, any later change to the module's inputs would
destroy the VM. Config changes after first boot travel over the Talos API.

`cluster_endpoint` and `node` must be values known before the VM exists (a
static public IP, or a DNS name you create), because `custom_data` must not
depend on the VM.

Inputs:

| Name | Required | Default | Description |
|---|---|---|---|
| `cluster_name` | yes | | Cluster name. |
| `cluster_endpoint` | yes | | Kubernetes API endpoint, `https://<name-or-ip>:6443`. Must be known before the VM exists. |
| `node` | yes | | Address the pipeline reaches the Talos API on. |
| `node_internal_ip` | yes | | The VM's private IP, used by the health check. |
| `vm_id` | yes | | VM resource ID. A change re-runs the bring-up (section 10). |
| `cert_sans` | no | `[]` | Extra names for the API server and Talos API certificates. Include the public IP or DNS name, which Azure NATs and the node does not see on its interface. |
| `config_patches` | no | `[]` | Extra machine config patches (YAML strings), applied last. They go into `custom_data` too. |
| `wait_for_health` | no | `true` | Run the health check before returning the kubeconfig. |
| `talos_version` | no | from `versions.json` | Talos version contract. Leave it unset. |
| `kubernetes_version` | no | from `versions.json` | Kubernetes version. Leave it unset. |

Outputs:

| Name | Sensitive | Description |
|---|---|---|
| `custom_data` | yes | Base machine config, base64-encoded, for `azurerm_linux_virtual_machine.custom_data`. |
| `kubeconfig` | yes | Admin kubeconfig. Returned after the health check when `wait_for_health` is `true`; otherwise as soon as it is fetched. |
| `talosconfig` | yes | `talosctl` client config for the node. |
| `image_version` | no | Gallery image version that matches this module ref. |

Pick the VM's image as `<gallery_image_definition_id>/versions/${module.talos.image_version}`.
Azure documents the image definition ID with no version as meaning the
gallery's latest version. That form is untested here (section 11), and with it
nothing guarantees the image's cache matches the module's add-ons.

**Ports.** The pipeline runner must reach the VM on TCP 50000 (Talos API) and
TCP 6443 (Kubernetes API). Both require the cluster's client certificates
from first boot. Service ports are yours to open.

**Custom-data size.** The module fails if the base config is over 48 KiB
(49152 bytes), below Azure's 64 KiB limit. The base config is about 11.6 KB,
so this only fires if you pass large `config_patches`. On a first run it fails
at apply, not at plan, because the cluster secrets do not exist at plan time;
it still fails before the VM or the node is touched.

**State.** The cluster secrets are generated by the module and live in the
pipeline's Terraform state. Protect the state as you would the cluster's CA.

## 7. What the cluster gives you

- **`LoadBalancer` services on the node's address.** Cilium (which also
  replaces kube-proxy) assigns a `LoadBalancer` service with no
  `loadBalancerClass` the node's address, and the service answers on that
  address at its port, as k3s ServiceLB does. On Azure the node knows only its
  private address, so that is the `EXTERNAL-IP` shown; Azure translates the
  VM's public address to it, so the service is reachable on both. Open the
  service ports in your network security group.
- **A default storage class, `local-path`.** local-path-provisioner creates
  volumes as directories under `/var/mnt/local-path-provisioner` on the OS
  disk. A PersistentVolumeClaim with no storage class gets one. Binding waits
  for the first pod that uses the claim. Size the OS disk for the image (the
  VHD virtual size in section 3) plus the platform's data.
- **metrics-server.** `kubectl top` works. The kubelet's serving certificates
  are signed by the cluster CA (`serverTLSBootstrap: true`), and
  kubelet-serving-cert-approver approves them, so metrics-server verifies the
  kubelet without `--kubelet-insecure-tls`.

The single node runs workloads; it carries no control-plane taint. There is no
ingress controller and Hubble is off.

## 8. Pod security

The cluster enforces no pod security level by default, as k3s does not, so a
Zarf package that works on k3s is not refused here for what its pods ask for.
The module sets this (`patches/pod-security.yaml`); Talos's own default is
`baseline` everywhere except `kube-system`.

The reason is the platform's service mesh. Linkerd injects an init container
that adds `NET_ADMIN` and `NET_RAW` into every meshed pod, and `baseline`
refuses those in any namespace that is not labelled privileged. A first
deploy on a test node failed exactly that way.

Violations of the `restricted` level are still written to the audit log and
shown as warnings by `kubectl` and Zarf; they are warnings only. To enforce a
level in one namespace, label it:

```yaml
metadata:
  labels:
    pod-security.kubernetes.io/enforce: baseline
```

Separately from pod security: the Talos kernel has nftables only, no legacy
iptables. Linkerd must be rendered with `proxyInit.iptablesMode: nft`, or its
init container fails with `iptables who? (do you need to insmod?)`.

The cluster is ready for Linkerd's CNI plugin (`linkerd2-cni`), which replaces
that init container. The image has util-linux-tools, which gives the host the
`nsenter` the plugin runs, and Cilium is set to leave the CNI config directory
to it (`cni.exclusive: false`) and to skip socket load balancing in pods
(`socketLB.hostNamespaceOnly: true`). For the Linkerd install on Talos:

- The `linkerd2-cni` chart defaults are right: `iptablesMode: nft`,
  `/etc/cni/net.d` and `/opt/cni/bin`.
- Install linkerd-cni before the control plane, and set `cniEnabled: true` on
  the control plane.
- The `linkerd-cni` namespace needs no pod security label here, as the cluster
  enforces none. If you enforce a level, it needs `privileged`.
- Set `repairController.enabled: true`. A Cilium restart rewrites its CNI
  config and drops the Linkerd entry until linkerd-cni puts it back; pods
  started in between fail validation, and the repair controller restarts them.

## 9. Deploy the platform

After `terraform apply`, deploy the Zarf packages against the module's
kubeconfig. This assumes your root has a sensitive output `kubeconfig` that
passes `module.talos.kubeconfig` through, as the example does:

```sh
terraform output -raw kubeconfig > kubeconfig
export KUBECONFIG=$PWD/kubeconfig
zarf package deploy <package> --connected --confirm
```

There is no `zarf init`. With `--connected`, pods keep their upstream image
references, which is what lets the image cache serve them. That Zarf leaves
the references untouched has not been confirmed yet (section 11).

## 10. Replacing and changing

- **A new image version means a new VM.** Talos and Kubernetes are not
  upgraded in place. Move the module ref to the new tag; the VM's
  `source_image_id` changes, Azure replaces the VM, and because `vm_id`
  changes the module pushes the config, bootstraps and fetches a new
  kubeconfig again. The cluster secrets are kept, so the new VM is a fresh
  cluster with the same certificate authority.
- **Add-ons do not update in place.** Talos applies the add-on manifests once:
  it creates what is missing and never updates or deletes anything. Re-applying
  against the same VM pushes machine config changes, but an add-on change
  only takes effect on a new VM.
- **Volumes are lost with the VM.** `local-path` volumes live on the OS disk,
  as with k3s today. Back up or re-create anything stateful before replacing
  the VM.

## 11. Not yet verified in Azure

**The image has never booted in Azure, nothing has been published to a
gallery, and the module has never run against a node.** The image build and
its checks have run locally with Nix; the GitHub workflows have never run.
The image has booted in a local QEMU VM and become a working cluster there,
configured with the module's patches and manifests by `nix run .#vm`;
[docs/local-vm-test.md](docs/local-vm-test.md) has the commands and what the
test showed.
Everything Azure-facing was checked only offline: `terraform validate` and module tests with overridden resources under
Terraform and OpenTofu, a dry run of the publish script, and validation of the
machine config with `talosctl`. Treat the first run as a test, and work
through this list in order.

From "First VM" on, the commands assume the example root,
`examples/azure-vm`, and are run from that directory with `talosctl` and
`kubectl` installed. Placeholders: `<publish-rg>` and `<gallery>` are the
`resource_group_name` and `gallery_name` outputs of `infra/image-publishing`;
`<rg>`, `<name>` and `<admin_cidr>` are the example's variables of those
names. The example's private node address is `10.0.1.10`. The image
definition is `talos-azure-base` unless you changed `image_definition_name`.

### One-time setup

- [ ] **`infra/image-publishing` applies.**
  Check `az account show` names the intended subscription, then
  `export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)` (the
  `azurerm` provider needs the subscription named explicitly, and this makes
  sure the apply lands in the one you intend), then
  `cd infra/image-publishing && terraform init && terraform apply`.
  Pass: apply completes and `terraform output` lists `client_id`,
  `tenant_id`, `subscription_id`, `resource_group_name`,
  `storage_account_name`, `storage_container_name`, `gallery_name`,
  `image_definition_name`, `location` and `gallery_image_definition_id`.
- [ ] **The image definition is Gen2 with no Trusted Launch.**
  `az sig image-definition show -g <publish-rg> -r <gallery> -i talos-azure-base --query "{gen:hyperVGeneration, os:osType, state:osState, features:features}"`.
  Pass: `gen` is `V2`, `os` is `Linux`, `state` is `Generalized`, and
  `features` is empty or has no `SecurityType` entry.
- [ ] **The `publish` environment is set up.** In GitHub, Settings,
  Environments, `publish`: the nine variables from the infra README are
  present, and the deployment rule allows only tags matching `v*`.

### First publish

- [ ] **Nix builds on a GitHub runner.** Open a pull request and watch the
  `ci` workflow. Pass: the `check` job is green. That proves three things no
  run has shown yet: Nix installs on the runner, the build sandbox can start
  bubblewrap after the "Allow user namespaces" step, and the test image
  builds within the runner's disk. If the image step fails with
  `bwrap: setting up uid map: Permission denied`, the AppArmor setting did
  not take.
- [ ] **A full-size build fits the runner.** In the publish run below, the
  "Free disk space" step passes its floor and `nix build .#vhd` finishes. If
  the disk fills, use a larger runner or a Nix binary cache (section 4).
- [ ] **Private images download in CI** (only if `images.nix` names any).
  Uncomment the registry steps in `publish.yml` and add the
  `extra-sandbox-paths` line it describes. Pass: `nix build .#vhd` downloads
  them. This path has never been tried.
- [ ] **The publish workflow runs on a tag.**
  `git tag v0.1.0 && git push origin v0.1.0` (the tag must equal
  `image_version` in `versions.json`), then `gh run watch`.
  Pass: the `publish` job is green, including the Azure login and the
  `Publish` step.
- [ ] **The "already exists" check works.** On the first run, the log of the
  `Publish` step continues past the check to `==> uploading`. That means
  `az sig image-version list` ran and counted no version of that name. If it
  stops with `cannot tell whether gallery image version ... exists`, the
  list itself failed; az's message above it says why (for example a wrong
  gallery or definition name in the environment variables).
- [ ] **`azcopy` uploads the sparse VHD efficiently.** In the `Publish` step
  log, the `azcopy copy` summary shows the transfer completed, and the
  upload time is in line with the non-zero data (the cache plus a few
  hundred MB), not the full virtual size.
- [ ] **The gallery accepts the blob.**
  `az sig image-version show -g <publish-rg> -r <gallery> -i talos-azure-base -e 0.1.0 --query provisioningState -o tsv`.
  Pass: `Succeeded`. This proves `az sig image-version create
  --os-vhd-storage-account ... --os-vhd-uri ...` takes the uploaded blob.
- [ ] **Re-publishing the same version is refused.** Re-run the workflow
  manually from the tag (the environment admits only `v*` refs):
  `gh workflow run publish.yml --ref v0.1.0 -f version=v0.1.0`.
  Pass: the `Publish` step fails with `gallery image version 0.1.0 already
  exists`, before uploading.
- [ ] **Shared-key access can be turned off** (optional hardening). Follow
  "To tighten after the first publish" in the infra README, then publish a
  new version. Pass: that publish succeeds with shared-key access disabled.
  If it fails, turn it back on and note it here.

### First VM

- [ ] **The example applies and the module completes.** In
  `examples/azure-vm`, with `terraform.tfvars` setting `location`,
  `resource_group_name`, `name`, `admin_cidr` and
  `gallery_image_definition_id`, check `az account show` names the intended
  subscription, then
  `export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)` (the
  `azurerm` provider needs it named explicitly) and
  `terraform init && terraform apply`.
  Pass: apply completes with no error. This covers: the VM boots as Gen2
  from the gallery image with `provision_vm_agent = false` and admin user
  `talos`; it configures itself from custom data; the add-on manifests are
  pushed to the configured node before bootstrap with no reboot; bootstrap
  runs; and the health check (`wait_for_health`) completes from where you
  ran Terraform. If apply hangs or fails at `data.talos_cluster_health`,
  set `wait_for_health = false` in the module call, apply again, and record
  that the health check cannot run from where Terraform runs.
  If apply hangs before that, or the node never answers on the Talos API,
  read the serial log (the example turns on boot diagnostics; Talos has no
  SSH): `az vm boot-diagnostics get-boot-log -g <rg> -n <name>`.
- [ ] **The VM is Gen2.**
  `az vm get-instance-view -g <rg> -n <name> --query instanceView.hyperVGeneration -o tsv`.
  Pass: `V2`.
- [ ] **The clients work.**
  `terraform output -raw kubeconfig > kubeconfig && terraform output -raw talosconfig > talosconfig && export KUBECONFIG=$PWD/kubeconfig TALOSCONFIG=$PWD/talosconfig`,
  then `talosctl version` and `kubectl get nodes -o wide`.
  Pass: `talosctl version` shows server `v1.14.7`; the node is `Ready`
  with version `v1.37.1` and `INTERNAL-IP` `10.0.1.10`.
- [ ] **Talos sees the cluster as healthy.**
  `talosctl health --control-plane-nodes 10.0.1.10`.
  Pass: every check ends in `OK`.

### Cluster checks

- [ ] **No control-plane taint.** `kubectl describe node | grep Taints`.
  Pass: `Taints: <none>`.
- [ ] **No load-balancer exclusion label.**
  `kubectl get node -o jsonpath='{.items[0].metadata.labels}' | grep -c exclude-from-external-load-balancers`.
  Pass: `0`.
- [ ] **The add-ons are running.**
  `kubectl get pods -A`.
  Pass: every pod (`cilium`, `cilium-operator`, `local-path-provisioner`,
  `metrics-server`, `kubelet-serving-cert-approver`, CoreDNS and the
  control plane) is `Running`, and there is no `kube-proxy` or
  `kube-flannel` pod.
- [ ] **The image's system extensions are loaded.** On the first Azure boot
  of each new image: `talosctl get extensions` and
  `talosctl list /usr/local/bin`.
  Pass: every name in `extensions.nix` is listed without `siderolabs/`, at
  the version in that build's `result/extensions.txt` (today
  `util-linux-tools` `2.42.2`, `kata-containers` `4.3.1`), and `/usr/local/bin`
  has `nsenter`.
- [ ] **A Kata pod runs.** First confirm the node can run VMs:
  `talosctl list /dev/kvm`. Then
  `kubectl run kata-test --image=docker.io/library/nginx:1.29-alpine --restart=Never --overrides='{"spec":{"runtimeClassName":"kata"}}'`
  and `kubectl exec kata-test -- uname -r`.
  Pass: `/dev/kvm` exists, the pod is `Running`, and `uname -r` prints the
  Kata guest's kernel, not the node's (`talosctl version` shows that one).
- [ ] **The image cache serves the system and add-on images.**
  `talosctl logs registryd`.
  Pass: the log shows the cache serving the Kubernetes system images
  (`registry.k8s.io/...`), Cilium (`quay.io/cilium/...`),
  local-path-provisioner and its `busybox` helper, metrics-server and
  `kubelet-serving-cert-approver`, with no error for any of them. The
  approver uses `imagePullPolicy: Always`, so check it in particular.
  Record the log line form here once seen.
- [ ] **A `LoadBalancer` service answers on the public address.** Open port
  80 to yourself first, since the example allows only 50000 and 6443:
  `az network nsg rule create -g <rg> --nsg-name <name> -n http-test --priority 120 --direction Inbound --access Allow --protocol Tcp --destination-port-ranges 80 --source-address-prefixes <admin_cidr>`.
  Then:
  `kubectl create deployment nginx --image=docker.io/nginxinc/nginx-unprivileged:1.31-alpine && kubectl expose deployment nginx --type=LoadBalancer --port=80 --target-port=8080`,
  `kubectl get service nginx`,
  `curl -sI http://$(terraform output -raw public_ip)/`.
  Pass: `EXTERNAL-IP` is `10.0.1.10`; `curl` returns `HTTP/1.1 200 OK`;
  `talosctl logs registryd` shows nginx served from the cache.
- [ ] **A claim with no storage class binds and is writable.**

  ```sh
  kubectl apply -f - <<'EOF'
  apiVersion: v1
  kind: PersistentVolumeClaim
  metadata: {name: pvc-test}
  spec:
    accessModes: [ReadWriteOnce]
    resources: {requests: {storage: 1Gi}}
  ---
  apiVersion: v1
  kind: Pod
  metadata: {name: pvc-test}
  spec:
    containers:
      - name: c
        image: docker.io/library/nginx:1.29-alpine
        command: [sh, -c, 'echo ok > /data/f && sleep 3600']
        volumeMounts: [{name: d, mountPath: /data}]
    volumes: [{name: d, persistentVolumeClaim: {claimName: pvc-test}}]
  EOF
  kubectl wait --for=condition=Ready pod/pvc-test --timeout=120s
  kubectl get pvc pvc-test
  kubectl exec pvc-test -- cat /data/f
  ```

  Pass: the PVC is `Bound` with storage class `local-path`, and the last
  command prints `ok`.
- [ ] **metrics-server works.** `kubectl top node` (allow a minute after
  boot). Pass: CPU and memory figures for the node.
- [ ] **No pod security level is enforced by default, and a label adds one.**

  ```sh
  kubectl create namespace psa-test
  kubectl -n psa-test run priv --image=docker.io/library/nginx:1.29-alpine \
    --overrides='{"spec":{"containers":[{"name":"priv","image":"docker.io/library/nginx:1.29-alpine","securityContext":{"privileged":true}}]}}'
  kubectl label namespace psa-test pod-security.kubernetes.io/enforce=baseline
  kubectl -n psa-test run priv2 --image=docker.io/library/nginx:1.29-alpine \
    --overrides='{"spec":{"containers":[{"name":"priv2","image":"docker.io/library/nginx:1.29-alpine","securityContext":{"privileged":true}}]}}'
  ```

  Pass: the first `run` creates the pod (with a warning about `restricted`)
  and it reaches `Running`; the second fails with
  `violates PodSecurity "baseline:latest"`.
- [ ] **An image not in the cache still starts.**
  `kubectl run notcached --image=docker.io/library/alpine:3.22 -- sleep 3600`,
  then `kubectl get pod notcached`.
  Pass: `Running`. The image was pulled from Docker Hub.
- [ ] **Disk use of the cache.** Find out whether images are copied from the
  `IMAGECACHE` partition into containerd's store, which would use their
  space twice: `talosctl mounts` and `talosctl usage --depth 1 /var/lib/containerd`.
  Pass: there is no fixed answer; record whether `/var/lib/containerd`
  grows by about the cached images' size, and size the OS disk
  (`os_disk_size_gb`) accordingly.

### Zarf deploy

- [ ] **`zarf package deploy --connected` leaves image references alone.**
  Deploy one platform package as in section 9, then
  `kubectl get pods -A -o jsonpath='{range .items[*]}{.spec.containers[*].image}{"\n"}{end}' | sort -u`
  and `talosctl logs registryd`.
  Pass: the pods' images are the upstream references from the package
  (no rewrite to a Zarf registry), and `registryd` shows cache hits for
  the platform images listed in `images.nix`.
- [ ] **Platform namespaces are labelled where needed.** Pass: every pod of
  the platform is `Running`; none is stuck with a `violates PodSecurity`
  event (`kubectl get events -A | grep PodSecurity` is empty).

Clean up the test objects with `kubectl delete namespace psa-test` and
`kubectl delete pod/pvc-test pvc/pvc-test pod/notcached deployment/nginx service/nginx`,
and remove the `http-test` security rule.

### Still open from the design

These items from the design's "Things to verify during the build" could not
be settled without Azure. All but the "latest" form are covered by a checkbox
above:

- Applying the add-on manifests to an already-configured node, before
  bootstrap, works through the Terraform provider and needs no reboot.
- The image boots as Gen2 with security type Standard.
- The `azurerm` form for "latest image version" (image definition ID with no
  `/versions/...`) is untested; the recommended form pins
  `module.talos.image_version`.
- `azcopy` handles the sparse fixed VHD efficiently.
- The `tag@digest` references the Cilium chart uses show as cache hits.
  (`cache-create` accepts them; the build proves that.)
- Whether images are copied from `IMAGECACHE` into containerd's store.
- `zarf package deploy --connected` leaves image references untouched.

Settled offline: the base config is about 11.6 KB against the 48 KiB budget;
the provider is `siderolabs/talos ~> 0.12.0`; metrics-server follows the
current Talos guide (`KubeletConfig` with `serverTLSBootstrap: true` and
kubelet-serving-cert-approver).
