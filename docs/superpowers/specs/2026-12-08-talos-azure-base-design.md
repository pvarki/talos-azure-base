# Talos Azure base: design

Date: 2026-12-08
Status: draft, awaiting approval

## Why this exists

Today a platform runs on a single Azure VM. A Terraform pipeline creates the VM, and cloud-init on the VM runs the k3s install script and then deploys the platform's Zarf packages (about 5 GB of container images) in Zarf's connected mode. Every image is pulled over the network after the VM boots.

Talos has no cloud-init and no shell, so both cloud-init jobs move. The cluster install becomes the Terraform module in this repo. The Zarf deploy becomes a pipeline step that runs after Terraform. The owner has agreed to that split.

This repo replaces the k3s VM with a Talos Linux VM and moves the bulk of the image pulling to build time. It has two jobs:

1. Build a Talos disk image for Azure that already contains the platform's container images, and publish it to Azure from CI.
2. Provide a Terraform module that turns a VM created from that image into a running single-node Kubernetes cluster that behaves like the k3s one for the things the platform relies on: `LoadBalancer` services, a default storage class and metrics-server.

The pre-loaded images are a speed-up, not a correctness requirement. Anything not in the image is pulled from its registry as usual.

## Goals

- One command builds the image locally, and the same command runs in CI.
- The list of images to pre-load is a YAML file in this repo. Adding an image is a one-line change.
- CI publishes each image as a version that deployments can pin, and deployments that do not pin get the latest.
- The existing Terraform pipeline calls one module and gets back a kubeconfig for a working cluster, ready for `zarf package deploy`.
- A `LoadBalancer` service is reachable on the VM's own address at the service's port, as with k3s ServiceLB.
- A default storage class named `local-path` provisions volumes on the node's disk, as with k3s.
- metrics-server is installed, as with k3s.

## Non-goals

- More than one node, or high availability.
- arm64.
- SecureBoot or Azure Trusted Launch.
- Working with no network at all. Talos, Zarf and the platform may still pull things.
- Running Zarf. The pipeline keeps doing that after Terraform.
- Working out the image list from the Zarf packages. The list is maintained by hand for now.
- Upgrading Talos or Kubernetes in place on a running VM. A new image version means a new VM.
- An ingress controller. The platform does not use Traefik.
- Creating the VM, network, DNS or firewall. The existing pipeline owns those.

## Anti-goals

These would make the result a failure even if it technically works.

- **Secrets in the image.** The image is shared by every deployment. It must contain no machine config, cluster secrets or registry credentials.
- **A cache miss that breaks boot.** A wrong or missing entry in the image list may only cost a network pull.
- **Silent drift.** If the cluster add-ons the module installs reference different image versions from the ones baked into the image, the cache does nothing and nobody notices. The versions must come from one place, and CI must check it.

## What was decided in conversation

Decided by the owner:

- Single-host Talos VM in Azure, hosting a platform.
- The image list is a new hardcoded YAML list, with nginx as the example entry.
- CI builds the image and uploads it to Azure. Deployments pin a version or take the latest.
- Publishing may start as a plain VHD blob. Use an Azure Compute Gallery if it is not much extra work.
- The bring-up is a Terraform module that the existing pipeline pulls in. The pipeline can reach the VM over the network and also configures its DNS and firewall.
- The pipeline runs Zarf after Terraform. The command is `zarf package deploy --connected`, with no `zarf init`. In that mode pods keep their upstream image references, which is what lets the cache serve them.
- metrics-server is needed.
- Talos's default pod security level stays as it is. Namespaces that need privileged pods are labelled privileged by hand, by whoever deploys them. The module does not relax the default.
- There is no Azure subscription to test in for now.
- Cilium is acceptable for networking and for the load balancer.
- Storage is node-local provisioning.
- No Traefik.

Everything else in this document is the designer's call. The calls that most affect the owner are listed under "Designer's calls" at the end.

## What is already proven

A throwaway local build on 2026-12-08 confirmed the central mechanism. The Talos docs only show it for the `metal` image, so this was the main risk.

- `talosctl images cache-create` built an OCI cache from the Kubernetes system images plus `docker.io/library/nginx:1.29-alpine` (286 MB).
- `imager azure --arch amd64 --image-cache /image-cache.oci` produced `azure-amd64.vhd.zst`.
- The image's partition table is EFI, BIOS, BOOT, META, IMAGECACHE. The IMAGECACHE partition is ext4 and was 343 MB, which is the cache plus 20% overhead.
- Inside the partition, nginx is stored under `manifests/docker.io/library/nginx/reference/1.29-alpine` and by digest. So the cache is looked up by registry, repository, and tag or digest.
- The decompressed file is a fixed VHD with a virtual size of exactly 11536 MiB, which meets Azure's two documented requirements (fixed VHD, 1 MiB alignment).

Not yet proven, because it needs Azure, and there is no Azure subscription to test in for now:

- That a VM created from this image boots and serves images from the cache.
- That the gallery accepts the VHD as a Gen2 image.
- Every part of the Terraform module.

The commands used:

```sh
docker run --rm ghcr.io/siderolabs/talosctl:v1.14.7 images k8s-bundle > images.txt
echo "docker.io/library/nginx:1.29-alpine" >> images.txt

docker run --rm -i --user "$(id -u):$(id -g)" --tmpfs /tmp -e HOME=/tmp \
  -v "$PWD/cache:/cache" ghcr.io/siderolabs/talosctl:v1.14.7 \
  images cache-create --image-cache-path /cache/image-cache.oci --images=- < images.txt

docker run --rm -t --privileged -v /dev:/dev -v "$PWD/out:/out" \
  -v "$PWD/cache/image-cache.oci:/image-cache.oci:ro" \
  ghcr.io/siderolabs/imager:v1.14.7 azure --arch amd64 --image-cache /image-cache.oci
```

The `talosctl` container image has no `/tmp`, so `cache-create` fails without `--tmpfs /tmp`.

## Versions

Pin these in one file that both the image build and the module read. Values are the latest stable releases on 2026-12-08.

| Component | Version |
|---|---|
| Talos | v1.14.7 |
| Kubernetes | v1.37.1 (what `talosctl images k8s-bundle` reports for v1.14.7) |
| Cilium | 1.20.5 |
| local-path-provisioner | v0.0.38 |

Talos v1.14 moved much of the machine config into separate documents (`ImageCacheConfig`, `KubeNodeConfig`, `KubeProxyConfig`, `KubeFlannelCNIConfig`, `KubeInlineManifestConfig`, `UserVolumeConfig`). Older `cluster.*` and `machine.features.*` fields found in blog posts are deprecated or gone. Use the v1.14 forms.

## Part 1: the image build

### Input

`images.yaml` at the repo root is the list the owner edits:

```yaml
images:
  - docker.io/library/nginx:1.29-alpine
```

References must be written the way the workloads reference them, with the registry spelled out, because the cache is looked up by registry, repository and tag or digest.

The build adds two more sets of images to that list on its own:

- The Kubernetes system images for the pinned Talos version, from `talosctl images k8s-bundle`, minus flannel and kube-proxy, which this cluster does not run.
- The images referenced by the cluster add-on manifests in the module (Cilium and local-path-provisioner, including local-path-provisioner's helper image). These are extracted from the rendered manifests, not typed in by hand. That is what prevents the drift named in the anti-goals.

### Steps

One entry point (a script or Makefile target, the builder's choice) does the following, and CI calls the same entry point:

1. Assemble the full image list.
2. Build the cache with `talosctl images cache-create`.
3. Build the disk image with `imager azure --image-cache`.
4. Decompress to `azure-amd64.vhd`.
5. Check the result: the VHD has an IMAGECACHE partition, is a fixed VHD, and its virtual size is a multiple of 1 MiB.

Publishing is a separate entry point, so a local build never needs Azure credentials:

6. Upload the VHD to a storage account container as a page blob.
7. Create an Azure Compute Gallery image version from that blob with `az sig image-version create --os-vhd-storage-account ... --os-vhd-uri ...`.

`talosctl` and `imager` run from their pinned container images, so the build machine needs only Docker, `zstd` and the Azure CLI or `azcopy`.

### Private registries

The platform's images may live in registries that need a login. The build must accept registry credentials in the standard Docker config form and pass them to `cache-create`. Credentials are used only to pull. Nothing from the Docker config may end up in the cache directory or the image.

### Versioning and CI

- CI is GitHub Actions.
- A pull request runs the build and the checks, and publishes nothing.
- A git tag `vX.Y.Z` builds and publishes gallery image version `X.Y.Z`. Gallery versions must be three numbers, which is why the tag is the source. The blob is named after the same version.
- A manual run can also publish, given a version.
- CI logs in to Azure with GitHub OIDC (a federated credential), not a stored secret.
- Deployments that pin use the image version's resource ID. Deployments that follow the latest reference the image definition without a version. The builder must confirm the exact `azurerm` form for "latest", because the Azure pages read during design did not show it.

The GitHub organisation and repository that the federated credential trusts are variables of the one-time Terraform, because this directory is not yet a git repository.

Disk space on the runner is a known constraint. With a 5 GB cache, the cache directory, the compressed image and the decompressed VHD together can exceed what a standard GitHub runner has free. The build should delete each intermediate file once the next step has consumed it, and the builder should measure a full-size build early. A synthetic list of public images adding up to about 5 GB is enough for that. Filling `images.yaml` with the platform's real images, and supplying credentials for their registries, is the owner's job.

### One-time Azure resources

The repo includes Terraform for what publishing needs, kept apart from the module that deployments use:

- a storage account and container for VHD blobs
- a Compute Gallery
- an image definition: Linux, x64, Hyper-V generation V2, generalized, and no Trusted Launch feature flags, because the image is not SecureBoot-signed
- the identity and role assignments that let the GitHub workflow upload blobs and create image versions

The gallery and the deployments are assumed to be in the same tenant and subscription. The region is a variable, and image versions are replicated only to that region unless more are listed. Sharing the gallery across tenants is out of scope.

The owner applies this once. The builder does not apply it without the owner's go-ahead.

## Part 2: the Terraform module

### Boundary

The pipeline creates the VM from the gallery image, with DNS and firewall rules. The module takes the address of that VM and returns a kubeconfig. It uses the `siderolabs/talos` provider and must work with both Terraform and OpenTofu.

### How config reaches the VM

In two steps, so the VM is never reachable in an unconfigured state. The owner asked for this.

1. **Custom-data carries the base machine config.** The module outputs it and the pipeline sets it on the VM resource. The base config is everything except the add-on manifests: cluster secrets, the endpoint, and every patch below other than the `KubeInlineManifestConfig` documents. The VM configures itself on first boot, and from then on the Talos API on port 50000 only accepts clients holding the cluster's certificate.
2. **The module pushes the add-on manifests over the authenticated Talos API** with `talos_machine_configuration_apply`. They cannot go in custom-data, because Azure limits it to 64 KB and the rendered Cilium manifest alone is likely larger.

Consequences the builder must handle:

- **Size.** The base config must stay well under 64 KB. Azure's docs do not say whether the limit applies before or after base64 encoding, so budget for 48 KB raw. Render it without the documentation comments (`docs = false`, `examples = false`), and fail the plan with a clear message if it is too big.
- **VM replacement.** `azurerm` replaces a VM when its custom-data changes. Talos reads custom-data only on first boot, so later changes mean nothing to a running VM. The example sets `ignore_changes` on custom-data, and the README tells pipeline authors to do the same. After first boot, config changes travel over the API in step 2.
- **Secrets in custom-data.** Microsoft advises against it. Talos on Azure is designed around it, Azure does not expose custom-data through the instance metadata service, and the same secrets already sit in the Terraform state. The owner preferred this to an open maintenance window.

### Sequence

1. `talos_machine_secrets` generates the cluster secrets. They live in the pipeline's Terraform state.
2. `talos_machine_configuration` (data source, `machine_type = "controlplane"`) renders the base config with the patches below, minus the add-on manifests. The module outputs it as custom-data.
3. The pipeline creates the VM with that custom-data. This happens outside the module.
4. `talos_machine_configuration_apply` pushes the same config plus the add-on manifests to the node.
5. `talos_machine_bootstrap` makes the one-time bootstrap call. Talos v1.14 has no automatic bootstrap.
6. `talos_cluster_kubeconfig` fetches the kubeconfig.
7. `talos_cluster_health` waits until the node is Ready, so the pipeline's Zarf step starts against a working cluster.

### Machine config patches

- **Image cache on.** Without this the baked-in cache is ignored.
  ```yaml
  apiVersion: v1alpha1
  kind: ImageCacheConfig
  local:
    enabled: true
  ```
- **Workloads on the single node.** A `KubeNodeConfig` that deletes the `node-role.kubernetes.io/control-plane` taint. It must also delete the `node.kubernetes.io/exclude-from-external-load-balancers` label, because Cilium's node-IP load balancer skips nodes that carry it.
- **No flannel, no kube-proxy.** A `KubeFlannelCNIConfig` with `$patch: delete`, and a `KubeProxyConfig` with `enabled: false`.
- **Cilium**, as a `KubeInlineManifestConfig`.
- **local-path-provisioner**, as a `KubeInlineManifestConfig`, plus a `UserVolumeConfig` for its directory.
- **metrics-server**, as a `KubeInlineManifestConfig`, plus whatever kubelet setting it needs (see below).
- **Certificate names.** The API server and Talos API certificates include the DNS name and address the pipeline passes in.
- **Caller's patches.** The module accepts extra config patches and applies them last.

### Cilium

Rendered with `helm template` from chart 1.20.5 with these values. All but the last four come from the Talos Cilium guide. Those four give the k3s-like load balancer, fit the operator to one node and keep the manifest free of secrets.

- `ipam.mode=kubernetes`
- `kubeProxyReplacement=true`
- `k8sServiceHost=localhost`, `k8sServicePort=7445` (Talos KubePrism)
- `securityContext.capabilities.ciliumAgent={CHOWN,KILL,NET_ADMIN,NET_RAW,IPC_LOCK,SYS_ADMIN,SYS_RESOURCE,DAC_OVERRIDE,FOWNER,SETGID,SETUID}`
- `securityContext.capabilities.cleanCiliumState={NET_ADMIN,SYS_ADMIN,SYS_RESOURCE}`
- `cgroup.autoMount.enabled=false`, `cgroup.hostRoot=/sys/fs/cgroup`
- `nodeIPAM.enabled=true`
- `defaultLBServiceIPAM=nodeipam`, so services with no `loadBalancerClass` get the node's address
- `operator.replicas=1`, because the cluster has one node
- Hubble off, so the rendered manifest contains no generated certificates

Node IPAM gives a service the node's ExternalIP if the node has one, otherwise its InternalIP. On Azure the node only knows its private address, and Azure translates the public address to it, so a service ends up reachable on both. That matches how k3s ServiceLB behaves on the same VM.

The rendered manifests are committed to the repo and regenerated by a script. CI fails if the committed files differ from a fresh render. This keeps the module free of a Helm provider, makes add-on changes visible in review, and gives the image build a fixed file to read image references from. The builder must check the render for anything secret before committing it. If Cilium cannot be rendered without key material, render at apply time instead and say so.

Talos applies inline manifests once. It creates missing resources and never updates or deletes them. That is acceptable here because a new version means a new VM.

### Storage

local-path-provisioner v0.0.38, following the Talos local storage guide:

- A `UserVolumeConfig` named `local-path-provisioner` with `volumeType: directory`. Talos mounts it at `/var/mnt/local-path-provisioner` on the OS disk.
- The provisioner's ConfigMap points `nodePathMap` at that path.
- The `local-path` storage class is marked default.
- The `local-path-storage` namespace carries `pod-security.kubernetes.io/enforce: privileged`.

Volumes therefore live on the VM's OS disk and are lost with the VM, as with k3s today. The pipeline should size the OS disk for the image (about 11 GB plus the cache) plus the platform's data.

### metrics-server

Installed the way the current Talos guide for metrics-server describes. From memory, that means turning on kubelet serving-certificate rotation in the machine config and installing a kubelet-serving-cert-approver next to metrics-server, so metrics-server can verify the kubelet without `--kubelet-insecure-tls`. The builder must read the v1.14 guide and follow it, and pin the versions in the shared versions file. The manifests are rendered, committed and fed into the image list the same way as the other add-ons.

### Pod security

Talos enforces the `baseline` pod security level in every namespace except `kube-system`. k3s enforces nothing. The owner chose to keep the Talos default. The module labels only its own add-on namespaces as privileged where they need it. Platform namespaces that need privileged, host-network or host-path pods must carry `pod-security.kubernetes.io/enforce: privileged`, set by the Zarf packages or the pipeline. The README must say this, because a package that worked on k3s can be rejected here.

### Keeping the module and the image in step

The module's committed add-on manifests and its Talos version match exactly one image build. A newer image with an older module, or the reverse, is the silent drift named in the anti-goals.

One git tag covers both. Tag `vX.Y.Z` publishes image version `X.Y.Z`, and the module at that tag outputs `image_version = "X.Y.Z"`, read from the shared versions file. The pipeline sources the module by git ref and uses that output to pick the gallery image version for the VM. So the pipeline chooses one thing, the module ref, and the image follows:

- To pin a deployment, pin the module ref.
- To follow the latest, track the newest tag of this repo.

This replaces "reference the gallery's latest version" as the recommended way to follow the latest. Azure's own "latest" still works for anyone who wants it, without the guarantee that the add-ons match the cache. CI must fail a tagged build if the tag and the versions file disagree.

### Replacing the VM

A new image version means a new VM, usually at the same address and in the same Terraform state. The module therefore takes the VM's resource ID as an input, and the config apply, bootstrap and kubeconfig steps are re-created whenever it changes. The cluster secrets are kept across a replacement, so the new VM is a fresh cluster with the same certificate authority.

Re-applying against an unchanged VM pushes config changes over the Talos API, but it does not change add-ons that are already installed, because Talos never updates inline manifests. Changing an add-on means replacing the VM.

### Inputs and outputs

Inputs, at minimum: cluster name, cluster endpoint (the DNS name the pipeline creates), the node address to reach the Talos API on, the VM's resource ID, extra certificate names, extra config patches. Talos and Kubernetes versions default to the pinned ones.

Outputs: custom-data for the VM, kubeconfig and talosconfig, all marked sensitive, and the matching image version.

The custom-data output must depend only on the secrets and the input variables, never on the VM, or Terraform sees a cycle. The cluster endpoint is therefore passed in as a name the pipeline knows before the VM exists.

The pipeline must open these ports to itself: 50000 (Talos API) and 6443 (Kubernetes API). Both require the cluster's client certificates from first boot. Service ports are the pipeline's business.

## Part 3: example and documentation

- `examples/` holds a complete Terraform root that creates a resource group, network, firewall rules, public address and a VM from the gallery image, then calls the module. It doubles as the end-to-end test and as the reference for wiring the real pipeline.
- The README covers: adding an image, building locally, how publishing and versioning work, the one-time Azure setup, using the module, the custom-data and `ignore_changes` wiring, the pod security note, and the Zarf step that follows (`zarf package deploy` with the module's kubeconfig).

## How we will know it works

Without Azure, on every pull request:

- The build runs with the nginx example and the image checks pass.
- `terraform validate` passes for the module, the example and the one-time resources.
- The committed add-on manifests match a fresh render.
- Every image referenced by the add-on manifests is in the assembled image list.

With Azure. The builder cannot run these, because there is no test subscription. They are written up as a checklist in the README for the owner to run against the example. Until they pass, the image boot and the whole module are untested, and the builder must say so when handing over:

- The VM boots and the module completes, and the node is Ready.
- `talosctl logs registryd` shows cache hits for the system images, Cilium, local-path-provisioner and nginx.
- An nginx Deployment with a `LoadBalancer` service gets the node's address and answers on the VM's public address.
- A PersistentVolumeClaim with no storage class binds, and a pod can write to it.
- `kubectl top node` returns figures.
- A privileged pod is rejected in an unlabelled namespace and admitted in a labelled one.
- A pod whose image is not in the cache still starts.

## Left to the builder

- Script language and layout, file names, and the Makefile-or-script choice.
- The exact form of the shared versions file.
- How image references are extracted from the rendered manifests.
- Module variable names, and whether the patches are YAML files or `yamlencode` in HCL.
- Blob naming, and whether old blobs are cleaned up once the gallery version exists.
- GitHub Actions details: runner, caching of pulled layers (`--image-layer-cache-path`), freeing disk space.

## Things to verify during the build

These were not confirmed by the docs read during design.

- That applying the add-on manifests to an already-configured node, before bootstrap, works through the Terraform provider and needs no reboot.
- The real size of the base config against the custom-data limit.
- That the Azure image boots as Gen2 with security type Standard.
- The `azurerm` reference form for "latest image version".
- That `azcopy` or `az storage blob upload --type page` handles the sparse fixed VHD efficiently.
- That `cache-create` accepts the `tag@digest` references the Cilium chart uses, and that those pulls show as cache hits.
- Whether images are copied from the IMAGECACHE partition into containerd's store. If they are, they take disk space twice, which matters for OS disk sizing.
- The latest `siderolabs/talos` provider version and its minimum for Talos v1.14 config documents.
- That `zarf package deploy --connected` leaves image references untouched. The owner says it does. The Zarf docs read during design describe a connected mode only for `zarf dev deploy`, so confirm with `registryd` logs on the first real deploy.
- The current Talos guide for metrics-server and the v1.14 form of its kubelet setting.

## Designer's calls

The owner did not decide these. They are listed so they can be rejected.

1. GitHub Actions for CI, with OIDC login to Azure.
2. Publishing goes to a Compute Gallery, through a blob. Git tag `vX.Y.Z` becomes image version `X.Y.Z`.
3. amd64 only, Gen2, no SecureBoot.
4. Changed at the owner's request: the base machine config goes in custom-data so the VM is never open, and only the add-on manifests are pushed over the Talos API. Pipelines must ignore later custom-data changes on the VM resource.
5. Cilium and local-path-provisioner are installed by the module as inline manifests, rendered ahead of time and committed.
6. Cilium replaces kube-proxy. Hubble is off.
7. Volumes live in a directory on the OS disk, not on a separate data disk.
8. The storage class is named `local-path` and is the default, matching k3s.
9. The repo includes Terraform for the one-time Azure resources, which the owner applies.
10. Cluster secrets live in the pipeline's Terraform state.
11. In-place upgrades are out of scope. New version, new VM.
12. One git tag versions both the image and the module, and the pipeline picks the image version from the module's output. This changes how "take the latest" works: it means tracking the newest tag of this repo.
13. The gallery and deployments share a tenant and subscription, in one region unless more are listed.
14. Replacing the VM keeps the cluster secrets and re-runs the bring-up.
15. Filling `images.yaml` with the platform's real images is the owner's job.

## Amendment, 2026-12-08: the build is driven by Nix

After the first implementation the owner asked for the build to be driven by Nix instead of make, so that builds are cached, and for the YAML inputs to become part of the Nix configuration. This section replaces the parts of "Part 1: the image build" it contradicts. Part 2, the module, is unchanged.

**What the owner asked for.** Nix instead of the Makefile, caching from Nix, the YAML files embedded in the Nix configuration.

**What changed.**

- **Input.** `images.yaml` is now `images.nix`, a Nix list. The add-on settings (`addons/*.yaml`) are now `nix/addons.nix`: Cilium's Helm values as a Nix attribute set, the kustomize patches as Nix values. `versions.json` stays JSON, because the Terraform module reads it; Nix reads the same file.
- **Steps.** A flake (`flake.nix`, `nix/`) replaces the Makefile and the Docker-based scripts. `nix build .#vhd` builds the image. Each container image is one fixed-output derivation, so Nix downloads it once and reuses it; the image cache, the disk image and the checked VHD are derivations on top. The imager runs from its own root filesystem under bubblewrap inside the Nix sandbox. Docker is no longer needed, and neither is root.
- **Lock file.** Nix needs the hash of every download before it makes it. `nix/lock.json` holds, per image, the digest its tag stood for and the hash of the download, and the hashes of the tools and add-on sources. `nix run .#lock` writes it. A tag is therefore pinned when it is locked, which the original design did not do: before, every build pulled whatever the tag stood for that day.
- **Checks.** `nix flake check` replaces `make test` and `make test-docker`. The Terraform checks stay outside it (`nix run .#test-tf`), because Terraform downloads providers.
- **Stale inputs.** The lists of system and add-on images are recorded in the lock, and each image download belongs to the Talos version whose `talosctl` wrote it. The VHD is only built if the lock agrees with what `talosctl` and the manifests name today and the committed manifests equal a fresh render, so a version bump without `nix run .#lock` stops the build instead of publishing an image with the old images.
- **Private registries.** `nix run .#lock` uses the caller's Docker credentials. A sandboxed download on another machine reads credentials only from `/etc/nix/talos-azure-base/registry-auth/config.json`, if that machine exposes the directory to builds. That exposes the file to every build on that machine, so it is for throwaway CI runners only. The rule that nothing from the credentials may end up in the image still holds. The Docker-era tests of the credential path went with the scripts they tested (`test_build_guard.sh`, `test_build_creds.sh`); the check for a credential-helper config moved into the download step and is untested, like the rest of that path.
- **Tool versions.** helm and kustomize come from nixpkgs, pinned by `flake.lock`, so `tools` is gone from `versions.json`. talosctl and the imager are still pinned by `talos` there.

**What was verified.** The rendered manifests are byte-identical to the Docker-era ones apart from their header line. The image cache partition of a Nix-built VHD holds the same blobs as a Docker-built one, apart from the cosign signatures, and every blob in it matched its digest when checked by hand. On every VHD the build now compares the partition, file by file, with the downloads it was made from.

**Designer's calls in this amendment.**

1. `versions.json` stays JSON, as above.
2. The machine config patches (`modules/talos-single-node/patches/*.yaml`) stay YAML files. Terraform reads them directly and the build does not use them.
3. The rendered manifests stay committed in the module, since a pipeline consumes the module from git without Nix. `nix flake check` fails if they differ from a fresh render.
4. Cosign signatures are no longer cached. They can be added to a registry after the image, which would change the hash of a download that is otherwise pinned. Nothing in the cluster verifies them.
5. The image cache's OCI wrapping is written by the build, not by `talosctl images cache-create`, whose own wrapping embeds a timestamp. The per-image downloads still come from `cache-create`.
6. Pull-request CI still builds a public test list (`tests/images.nix`), not `images.nix`.
7. CI has no Nix binary cache yet. Which cache to use is the owner's choice.
8. Terraform is the one unfree package the flake allows.

## Amendment, 2026-12-08: pod security default

The first deploy of the platform package on a test node (a local VM booted from the image) failed: Linkerd's init container adds `NET_ADMIN` and `NET_RAW`, and Talos's default `baseline` level refused every Linkerd pod. Linkerd injects that container into every meshed pod, so labelling namespaces by hand would mean labelling all of them. The owner asked for the exception to be added.

This replaces the decision "Talos's default pod security level stays as it is" and the "Pod security" section of Part 2. The module now patches the `PodSecurity` admission config to `enforce: privileged` by default (`patches/pod-security.yaml`), which is what k3s does. `audit` and `warn` stay at `restricted`. The check in "How we will know it works" turns around: a privileged pod is admitted in an unlabelled namespace, and refused in one labelled `baseline`.

Found in the same test, and not something the image or module can change: the Talos kernel has no legacy iptables, so Linkerd must be rendered with `proxyInit.iptablesMode: nft`. Not yet tested: Linkerd's documentation asks for Cilium's socket-level load balancing to be limited to the host namespace (`socketLB.hostNamespaceOnly`), which this design does not set.
