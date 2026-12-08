# talos-azure-base

This repo builds a [Talos Linux](https://www.talos.dev) disk image for Azure
with a list of container images already loaded into it, and publishes it to an
Azure Compute Gallery from GitHub Actions. It also ships a Terraform module,
`modules/talos-single-node`, that turns a VM created from that image into a
single-node Kubernetes cluster and returns a kubeconfig. The cluster offers
what a k3s VM offers the platform: `LoadBalancer` services on the node's
address, a default `local-path` storage class and metrics-server.

> **Nothing here has run in Azure yet.** The image build and its checks run
> locally and in CI. Booting the image, publishing it and the module have only
> been checked offline. See [Not yet verified in Azure](#11-not-yet-verified-in-azure)
> for the checklist that proves them.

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
- **`talosctl`**: the Talos CLI. Install the version in `versions.json`
  (`talos`) to run the checks in section 11.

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

Add one line to `images.yaml` and open a pull request:

```yaml
images:
  - docker.io/library/nginx:1.29-alpine
  - registry.example.com/team/app:1.4.2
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
manifests in `modules/talos-single-node/manifests/`. `scripts/image-list.sh`
prints the assembled list.

Pull-request CI checks the format of every reference in `images.yaml`
(registry host, tag or digest) through `make test`, but it builds a fixed
public test list (`tests/fixtures/images-build.yaml`), not `images.yaml`. The
real list is pulled only by the publish workflow, so an image that does not
exist or needs credentials CI lacks shows up when you publish. To check that
before tagging, run `make build` (pulls them).

### Private registries

The build reads registry credentials from `$DOCKER_CONFIG/config.json`
(default `~/.docker/config.json`), mounts it read-only into the container that
pulls the images, and never copies it. Nothing from it ends up in the image.

The file must hold plain `auths` entries. A config that uses a credential
helper (`credsStore` or `credHelpers`, which Docker Desktop sets by default) is
rejected, because the build container cannot run the helper. Locally, point
`DOCKER_CONFIG` at a separate directory and write the `auths` entry by hand.
Do not use `docker login` for this: on Linux it writes `credsStore` whenever a
`docker-credential-*` binary is on `PATH`, even into a fresh directory, and the
build then rejects the config.

```sh
mkdir -p ~/.docker-build
auth=$(printf '%s' '<user>:<token>' | base64 -w0)
cat > ~/.docker-build/config.json <<EOF
{"auths": {"registry.example.com": {"auth": "$auth"}}}
EOF
chmod 600 ~/.docker-build/config.json  # it holds a token
DOCKER_CONFIG=~/.docker-build make build
```

Add one entry under `auths` per registry. For images that are all public, an
empty directory works.

In CI, add one `docker/login-action` step per registry to
`.github/workflows/publish.yml`, before `make build`. There is a commented
example in the file. That action writes plain `auths` entries, which is the
form the build accepts.

## 3. Build locally

Prerequisites: Linux, Docker (the disk image step runs a `--privileged`
container that uses loop devices), `zstd`, `jq` and `sfdisk`. `qemu-img` is
needed only for `make test`. `talosctl`, `imager`, `helm` and `kustomize` run
from pinned container images; you do not install them.

```sh
make build
```

What lands in `_out/`:

| Path | What it is |
|---|---|
| `_out/azure-amd64.vhd` | The disk image: a fixed VHD, ready to upload. |
| `_out/images.txt` | Every image that went into the cache, one per line. |

The build deletes its intermediates (`_out/image-cache.oci`,
`_out/azure-amd64.vhd.zst`, and the staging directory under `_out/tmp/`) as
soon as the next step has consumed them. Its last step checks that the VHD is
a fixed VHD, that its virtual size is a multiple of 1 MiB, and that it has an
`IMAGECACHE` partition, then prints the sizes. `scripts/check-vhd.sh FILE`
runs the same check on its own.

To build from a different list: `scripts/build.sh --images FILE`.

Measured sizes and times:

| List | VHD virtual size | IMAGECACHE partition | Peak use of `_out/` | Time |
|---|---|---|---|---|
| Default (16 images, nginx example) | 11956 MiB | 763 MiB | not measured | about 90 s |
| About 5.3 GB of public images | 16489 MiB | 5296 MiB | 17.4 GB | 333 s |

The full-size figures were measured before the cache was staged on disk. The
cache build now stages under `_out/tmp/`, which adds roughly the cache size
again to the peak while it runs; that has not been re-measured at full size.
Docker's storage for the tool images comes on top. Staging on disk keeps
memory use small (47 MiB peak on the default list). CI removes a fixed set of
preinstalled directories from the runner, then fails early if less than 30 GB
is free for a publish, or 15 GB for the pull-request build of the test list.

Other targets:

| Command | What it does |
|---|---|
| `make test` | Offline tests. No Docker needed. |
| `make test-docker` | Re-renders the add-on manifests and checks them against the committed files, validates the machine config patches, and runs a full build of the test list. |
| `make test-tf` | `fmt`, `validate` and the module tests, under both `terraform` and `tofu`. |
| `make render` | Re-renders the add-on manifests from `addons/` into the module. |
| `make publish VERSION=vX.Y.Z` | Publishes `_out/azure-amd64.vhd`. Normally CI does this; see section 4. |

## 4. Versions and releases

`versions.json` is the one place every version lives. The build, the render
script and the module all read it:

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

To release:

1. Set `image_version` in `versions.json` to the new version, `X.Y.Z` (three
   numbers; gallery versions allow nothing else).
2. If you changed an add-on version (`cilium`, `local_path_provisioner`,
   `busybox`, `metrics_server`, `kubelet_serving_cert_approver`) or anything
   under `addons/`, run `make render` and commit the regenerated files in
   `modules/talos-single-node/manifests/`. CI (`make test-docker`) fails if
   the committed manifests differ from a fresh render.
3. Merge, then tag the commit and push the tag:

   ```sh
   git tag vX.Y.Z
   git push origin vX.Y.Z
   ```

The tag starts `.github/workflows/publish.yml`, which builds the image from
`images.yaml` and publishes gallery image version `X.Y.Z`, uploaded as blob
`talos-azure-base-X.Y.Z.vhd`. The publish step refuses a tag that does not
equal `image_version`, and refuses a version that already exists in the
gallery, before uploading anything. A manual run of the workflow
(`workflow_dispatch`, input `version`) publishes the same way.

**One tag covers the image and the module.** The module at tag `vX.Y.Z`
outputs `image_version = "X.Y.Z"`, and its add-on manifests reference exactly
the images baked into that image version. A pipeline picks one thing, the
module ref, and the image follows. To pin a deployment, pin the ref. To follow
the latest, move to the newest tag of this repo.

To publish from your own machine instead of CI, log in with `az login`, set
`AZURE_RESOURCE_GROUP`, `AZURE_STORAGE_ACCOUNT`, `AZURE_STORAGE_CONTAINER`,
`AZURE_GALLERY_NAME`, `AZURE_IMAGE_DEFINITION` and `AZURE_LOCATION`, run
`make build`, then `make publish VERSION=vX.Y.Z`. `scripts/publish.sh
--dry-run vX.Y.Z` prints the `az` and `azcopy` commands without running them.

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
2. The module pushes the full config, with the Cilium, local-path-provisioner
   and metrics-server manifests, over the authenticated Talos API, bootstraps
   the node, fetches the kubeconfig and waits for the cluster to be healthy.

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

Talos enforces the Kubernetes `baseline` pod security level in every namespace
except `kube-system`. k3s enforces nothing. **A Zarf package that worked on
k3s can be rejected here.** Pods that need privileged mode, host networking,
host ports or host paths are refused in a namespace without a label.

Any namespace that needs such pods must carry:

```yaml
metadata:
  labels:
    pod-security.kubernetes.io/enforce: privileged
```

Set it in the Zarf package or in the pipeline, for example
`kubectl label namespace <name> pod-security.kubernetes.io/enforce=privileged`.
The module labels only its own add-on namespace (`local-path-storage`) and
does not relax the default anywhere else.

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
its checks have run locally. Everything Azure-facing was checked only
offline: `terraform validate` and module tests with overridden resources under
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
  `kubectl create deployment nginx --image=docker.io/library/nginx:1.29-alpine && kubectl expose deployment nginx --type=LoadBalancer --port=80`,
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
- [ ] **Pod security is enforced, and the label lifts it.**

  ```sh
  kubectl create namespace psa-test
  kubectl -n psa-test run priv --image=docker.io/library/nginx:1.29-alpine \
    --overrides='{"spec":{"containers":[{"name":"priv","image":"docker.io/library/nginx:1.29-alpine","securityContext":{"privileged":true}}]}}'
  kubectl label namespace psa-test pod-security.kubernetes.io/enforce=privileged
  kubectl -n psa-test run priv --image=docker.io/library/nginx:1.29-alpine \
    --overrides='{"spec":{"containers":[{"name":"priv","image":"docker.io/library/nginx:1.29-alpine","securityContext":{"privileged":true}}]}}'
  ```

  Pass: the first `run` fails with `violates PodSecurity "baseline:latest"`;
  the second creates the pod and it reaches `Running`.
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
  the platform images listed in `images.yaml`.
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
