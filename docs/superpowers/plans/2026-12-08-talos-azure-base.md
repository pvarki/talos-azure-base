# Talos Azure Base Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a Talos Linux disk image for Azure with container images pre-loaded, publish it from CI, and provide a Terraform module that turns a VM made from it into a single-node cluster with k3s-like load balancing, storage and metrics.

**Architecture:** Bash scripts assemble an image list (hand-edited `images.yaml` + Kubernetes system images + images found in committed add-on manifests), build a Talos image cache, and bake it into an Azure VHD with the Talos imager. A Terraform module renders the machine config, hands the base config out as custom-data, pushes the add-on manifests over the Talos API, bootstraps, and returns a kubeconfig. One `versions.json` pins everything for both halves.

**Tech Stack:** Bash, Docker (pinned `talosctl`, `imager`, `helm`, `kustomize` container images), Terraform/OpenTofu with the `siderolabs/talos` and `hashicorp/azurerm` providers, GitHub Actions, Azure Compute Gallery.

**Spec:** `docs/superpowers/specs/2026-12-08-talos-azure-base-design.md`. Read it before starting any task. The section "What is already proven" has working commands for the cache and imager steps.

## Global Constraints

- Talos `v1.14.7`, Kubernetes `v1.37.1`, Cilium `1.20.5`, local-path-provisioner `v0.0.38`. Every version is read from `versions.json`. No script, manifest source or `.tf` file repeats a version literal.
- Use Talos v1.14 config documents (`ImageCacheConfig`, `KubeNodeConfig`, `KubeProxyConfig`, `KubeFlannelCNIConfig`, `KubeInlineManifestConfig`, `UserVolumeConfig`). Do not use deprecated `cluster.*` or `machine.features.*` equivalents.
- amd64 only. Hyper-V generation V2. No SecureBoot or Trusted Launch flags.
- The image must contain no machine config, cluster secrets or registry credentials.
- `talosctl`, `imager`, `helm` and `kustomize` run from pinned container images. The build machine needs only Docker, `zstd`, `jq`, `qemu-img`, `sfdisk` and (for publishing) `az` and `azcopy`.
- The `talosctl` container has no `/tmp`. Always run it with `--tmpfs /tmp -e HOME=/tmp`.
- Terraform code must pass under both `terraform` and `tofu`. `required_version = ">= 1.7"`.
- There is no Azure subscription to test in. Never run `terraform apply`, `az` or `azcopy` against Azure. Azure-facing code is checked by `validate`, by tests with overridden resources, and by dry runs.
- Hubble is off. Cilium replaces kube-proxy.
- Storage class is named `local-path` and is the default. Its path is `/var/mnt/local-path-provisioner`.
- Talos's default pod security level is not relaxed. Only add-on namespaces that need it are labelled privileged.
- Commits follow Conventional Commits.
- When a step says to read a doc page, start from `https://docs.siderolabs.com/llms.txt` to find the current URL. Talos pages can be read as markdown by appending `.md`.

## Review Focus

Inputs and conditions the spec implies and people will hit. Each has a test in the task that owns the code.

1. **An `images.yaml` entry with no registry or no tag** (`nginx`, `docker.io/library/nginx`). The cache is looked up by registry, repository and tag, so such an entry would never hit. Expected: the build stops and names the entry. (Task 2)
2. **A git tag that disagrees with `versions.json`, or a version that is not three numbers.** Expected: publish stops before anything is uploaded. (Task 8)
3. **Caller-supplied config patches that push custom-data over the limit.** Expected: the plan fails with a message that names the limit and the actual size. (Task 5)
4. **A Docker config that uses a credential helper** (`credsStore`), which cannot work inside the `talosctl` container. Expected: the build stops with a message saying plain `auths` entries are required, instead of failing later with an auth error. (Task 4)
5. **An add-on manifest edited by hand, or a version bumped without re-rendering.** Expected: the check mode of the render script fails and shows the diff. (Task 1)

## File Structure

| Path | Responsibility |
|---|---|
| `versions.json` | The only place versions are pinned, including `image_version`. |
| `images.yaml` | The hand-edited list of images to pre-load. |
| `Makefile` | Entry points: `test`, `test-docker`, `render`, `build`, `publish`. |
| `scripts/lib.sh` | Shared helpers: read `versions.json`, run pinned tool containers. |
| `scripts/render-manifests.sh` | Render the add-on manifests into the module. `--check` compares with the committed files. |
| `scripts/image-list.sh` | Print the full, validated image list. |
| `scripts/check-vhd.sh` | Verify a VHD is fixed, 1 MiB aligned and has an IMAGECACHE partition. |
| `scripts/build.sh` | List, cache, imager, decompress, check. |
| `scripts/publish.sh` | Upload the VHD and create the gallery image version. |
| `addons/` | Helm values and kustomize sources the manifests are rendered from. |
| `modules/talos-single-node/` | The Terraform module. `manifests/` holds the rendered add-ons, `patches/` the static config documents. |
| `infra/image-publishing/` | One-time Azure resources for publishing. |
| `examples/azure-vm/` | A complete root that creates a VM and calls the module. |
| `tests/` | Bash tests. `tests/lib.sh` is the assert helper, `tests/run.sh` the runner. |
| `.github/workflows/ci.yml`, `publish.yml` | CI. |
| `README.md` | Usage and the Azure verification checklist. |

---

### Task 1: Scaffold, pinned versions and rendered add-on manifests

**Files:**
- Create: `.gitignore`, `versions.json`, `Makefile`, `scripts/lib.sh`, `scripts/render-manifests.sh`
- Create: `addons/cilium/values.yaml`, `addons/local-path-provisioner/kustomization.yaml`, `addons/metrics-server/kustomization.yaml`
- Create (generated): `modules/talos-single-node/manifests/cilium.yaml`, `local-path-provisioner.yaml`, `metrics-server.yaml`
- Test: `tests/lib.sh`, `tests/run.sh`, `tests/test_versions.sh`, `tests/docker/test_render.sh`

**Interfaces:**
- Produces: `versions.json` keys `image_version`, `talos`, `kubernetes`, `cilium`, `local_path_provisioner`, `metrics_server`, `kubelet_serving_cert_approver`, and `tools.helm`, `tools.kustomize` (container image references).
- Produces: `scripts/lib.sh` functions `version KEY` (prints a value from `versions.json`), `talosctl_c ARGS...`, `helm_c ARGS...`, `kustomize_c ARGS...` (run the pinned containers with the repo mounted at the same path and the caller's uid).
- Produces: `scripts/render-manifests.sh [--check]`. Without a flag it rewrites the three manifest files. With `--check` it renders to a temp dir, prints a diff and exits 1 if anything differs.
- Produces: `tests/lib.sh` functions `assert_eq EXPECTED ACTUAL MSG`, `assert_contains HAYSTACK NEEDLE MSG`, `assert_not_contains HAYSTACK NEEDLE MSG`, `assert_fails MSG CMD...` (passes when CMD exits non-zero; captures combined output in `$OUTPUT`). `tests/run.sh [DIR]` runs every `test_*.sh` in `tests/` (or DIR) and exits non-zero if any fails.
- Produces: `make test` (runs `tests/run.sh`), `make test-docker` (runs `tests/run.sh tests/docker`), `make render`.
- Convention: the tool containers see only the repository, mounted at its own path. Tests that hand files to a tool container create them under `_out/tmp/`, not in a system temp directory. Every test sources `tests/lib.sh` and `scripts/lib.sh`; the snippets below omit those lines and the temp-dir setup (`T`).

- [ ] **Step 1: Initialise the repository**

Run `git init -b main`. `.gitignore` covers `_out/`, `.terraform/`, `*.tfstate*`, `.terraform.lock.hcl` is NOT ignored.

- [ ] **Step 2: Write the test helpers and the failing versions test**

`tests/test_versions.sh`:

```bash
source "$(dirname "$0")/lib.sh"; source scripts/lib.sh
assert_eq "v1.14.7" "$(version talos)" "talos pin"
assert_eq "v1.37.1" "$(version kubernetes)" "kubernetes pin"
assert_eq "1.20.5" "$(version cilium)" "cilium pin"
assert_eq "v0.0.38" "$(version local_path_provisioner)" "local-path pin"
[[ "$(version image_version)" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "image_version must be three numbers"
for k in metrics_server kubelet_serving_cert_approver tools.helm tools.kustomize; do
  [[ -n "$(version "$k")" ]] || fail "$k is not pinned"
done
assert_fails "unknown key must fail" version nope
```

- [ ] **Step 3: Run it and see it fail**

Run: `make test`. Expected: FAIL, `scripts/lib.sh` missing.

- [ ] **Step 4: Create `versions.json` and `scripts/lib.sh`**

`image_version` starts at `0.1.0`. Pin `metrics_server` and `kubelet_serving_cert_approver` to the latest release tags, found with `gh api repos/kubernetes-sigs/metrics-server/releases/latest --jq .tag_name` and the same for `alex1989hu/kubelet-serving-cert-approver`. Pin `tools.helm` and `tools.kustomize` to current tagged images (`alpine/helm:<tag>`, `registry.k8s.io/kustomize/kustomize:<tag>`), not `latest`. `version` reads with `jq -er`.

- [ ] **Step 5: Run the versions test**

Run: `make test`. Expected: PASS.

- [ ] **Step 6: Write the failing render test**

`tests/docker/test_render.sh`:

```bash
source "$(dirname "$0")/../lib.sh"
M=modules/talos-single-node/manifests
scripts/render-manifests.sh --check || fail "committed manifests differ from a fresh render"

c=$(cat $M/cilium.yaml)
assert_contains "$c" "kube-proxy-replacement" "cilium replaces kube-proxy"
assert_contains "$c" "nodeipam" "node IPAM is the default LB IPAM"
assert_contains "$c" "localhost" "KubePrism host"
assert_contains "$c" "7445" "KubePrism port"
assert_not_contains "$c" "hubble-relay" "hubble is off"
assert_not_contains "$c" "SYS_MODULE" "SYS_MODULE dropped"
for needle in "tls.key" "ca.key" "BEGIN CERTIFICATE" "PRIVATE KEY"; do
  assert_not_contains "$c" "$needle" "no key material in cilium.yaml"
done

l=$(cat $M/local-path-provisioner.yaml)
assert_contains "$l" "/var/mnt/local-path-provisioner" "provisioner path"
assert_contains "$l" 'storageclass.kubernetes.io/is-default-class: "true"' "default class"
assert_contains "$l" "pod-security.kubernetes.io/enforce: privileged" "namespace label"
assert_contains "$l" "name: local-path" "storage class name"

m=$(cat $M/metrics-server.yaml)
assert_contains "$m" "kubelet-serving-cert-approver" "approver included"
assert_not_contains "$m" "kubelet-insecure-tls" "kubelet is verified"

# every image reference carries a registry and a tag or digest
bad=$(grep -hE '^\s*-?\s*image:' $M/*.yaml | sed -E 's/.*image:\s*"?([^"]+)"?\s*$/\1/' \
      | grep -vE '^[a-z0-9.-]+\.[a-z]{2,}(:[0-9]+)?/[^:@]+(:[^@]+)?(@sha256:[a-f0-9]{64})?$' || true)
assert_eq "" "$bad" "unqualified image references"

# review focus 5: a hand edit is caught
cp $M/metrics-server.yaml /tmp/ms.bak; echo "# edited" >> $M/metrics-server.yaml
assert_fails "--check must catch a hand edit" scripts/render-manifests.sh --check
cp /tmp/ms.bak $M/metrics-server.yaml
```

Use the session scratch directory instead of `/tmp` if one is provided.

- [ ] **Step 7: Run it and see it fail**

Run: `make test-docker`. Expected: FAIL, `scripts/render-manifests.sh` missing.

- [ ] **Step 8: Write the add-on sources**

- `addons/cilium/values.yaml`: exactly the values listed in the spec's "Cilium" section, plus `hubble.enabled: false`. Rendered with `helm template cilium cilium --repo https://helm.cilium.io --version $(version cilium) --namespace kube-system -f addons/cilium/values.yaml`.
- `addons/local-path-provisioner/kustomization.yaml`: resource `github.com/rancher/local-path-provisioner/deploy?ref=<version>` with the three patches from the Talos local storage guide (`https://docs.siderolabs.com/kubernetes-guides/csi/local-storage.md`): ConfigMap `nodePathMap` path, StorageClass default annotation, Namespace privileged label. Add a fourth patch that sets the helper pod image in the ConfigMap to a fully qualified, tagged reference (`docker.io/library/busybox:<tag>`).
- `addons/metrics-server/kustomization.yaml`: read the Talos guide for deploying metrics-server and follow it. It combines `kubelet-serving-cert-approver`'s standalone install and metrics-server's `components.yaml`, both at the pinned tags. Fully qualify any image the upstream manifests leave unqualified.
- The kustomize `ref=` and URL versions cannot read `versions.json`. `render-manifests.sh` must substitute them at render time (for example with `kustomize edit` on a temp copy), so the committed kustomizations hold a placeholder, not a version.

- [ ] **Step 9: Write `scripts/render-manifests.sh` and render**

Run: `make render`, then `make test-docker`. Expected: PASS.

If Cilium still renders key material with Hubble off, find the chart value that removes it and add it to `values.yaml`. If none exists, stop and report: the spec's fallback (render at apply time) changes Task 5.

- [ ] **Step 10: Commit**

```bash
git add -A
git commit -m "feat: pin versions and render cluster add-on manifests"
```

---

### Task 2: Image list

**Files:**
- Create: `images.yaml`, `scripts/image-list.sh`
- Test: `tests/test_image_list.sh`, `tests/fixtures/k8s-bundle.txt`, `tests/fixtures/images-*.yaml`

**Interfaces:**
- Consumes: `version`, `talosctl_c` from `scripts/lib.sh`; `modules/talos-single-node/manifests/*.yaml`.
- Produces: `scripts/image-list.sh [--images FILE] [--k8s-bundle-file FILE]`. Prints one image reference per line, sorted, no duplicates. `--images` defaults to `images.yaml`. Without `--k8s-bundle-file` it runs `talosctl_c images k8s-bundle`. Exits non-zero with a message on stderr naming the offending entry if any entry lacks a registry host or a tag/digest.

- [ ] **Step 1: Create `images.yaml`**

```yaml
# Container images baked into the base image.
# Write each reference exactly as the workload does, with registry and tag.
images:
  - docker.io/library/nginx:1.29-alpine
```

- [ ] **Step 2: Write the failing tests**

`tests/fixtures/k8s-bundle.txt` holds the ten system images `talosctl images k8s-bundle` prints for v1.14.7: flannel, coredns, etcd, pause, kube-apiserver, kube-controller-manager, kube-scheduler, kube-proxy, kubelet, kube-network-policies. Generate it once with `talosctl_c images k8s-bundle` and commit it.

```bash
source "$(dirname "$0")/lib.sh"
B=tests/fixtures/k8s-bundle.txt
out=$(scripts/image-list.sh --k8s-bundle-file $B)

assert_contains "$out" "docker.io/library/nginx:1.29-alpine" "user image included"
assert_contains "$out" "registry.k8s.io/kube-apiserver:v1.37.1" "system image included"
assert_not_contains "$out" "flannel" "flannel dropped"
assert_not_contains "$out" "kube-proxy" "kube-proxy dropped"
assert_eq "$(sort -u <<<"$out")" "$out" "sorted and unique"

# every image in the add-on manifests is in the list (the drift check)
for img in $(grep -hE '^\s*-?\s*image:' modules/talos-single-node/manifests/*.yaml \
             | sed -E 's/.*image:\s*"?([^"]+)"?\s*$/\1/' | sort -u); do
  assert_contains "$out" "$img" "add-on image $img is in the list"
done

# tolerant input: comments, blank lines, quotes, duplicates, empty list
out2=$(scripts/image-list.sh --k8s-bundle-file $B --images tests/fixtures/images-messy.yaml)
assert_eq "1" "$(grep -c 'nginx:1.29-alpine' <<<"$out2")" "duplicates collapse, quotes stripped"
scripts/image-list.sh --k8s-bundle-file $B --images tests/fixtures/images-empty.yaml >/dev/null \
  || fail "an empty list is valid"

# review focus 1
assert_fails "no registry" scripts/image-list.sh --k8s-bundle-file $B --images tests/fixtures/images-noregistry.yaml
assert_contains "$OUTPUT" "nginx:1.29" "error names the entry"
assert_fails "no tag" scripts/image-list.sh --k8s-bundle-file $B --images tests/fixtures/images-notag.yaml
assert_contains "$OUTPUT" "docker.io/library/nginx" "error names the entry"
assert_fails "missing file" scripts/image-list.sh --k8s-bundle-file $B --images tests/fixtures/nope.yaml
```

Fixtures: `images-messy.yaml` has a comment line, a blank line, `"docker.io/library/nginx:1.29-alpine"` quoted and the same entry again unquoted. `images-empty.yaml` is `images: []`. `images-noregistry.yaml` has `nginx:1.29`. `images-notag.yaml` has `docker.io/library/nginx`.

- [ ] **Step 3: Run and see them fail**

Run: `make test`. Expected: FAIL, script missing.

- [ ] **Step 4: Implement `scripts/image-list.sh`**

Parse `images.yaml` as a flat list of `- item` lines (no YAML library). A valid reference matches `^[a-z0-9.-]+\.[a-z]{2,}(:[0-9]+)?/[^:@ ]+(:[^@ ]+)?(@sha256:[a-f0-9]{64})?$` and has a tag or a digest.

- [ ] **Step 5: Run the tests**

Run: `make test`. Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add -A && git commit -m "feat: assemble and validate the image list"
```

---

### Task 3: VHD check

**Files:**
- Create: `scripts/check-vhd.sh`
- Test: `tests/test_check_vhd.sh`

**Interfaces:**
- Produces: `scripts/check-vhd.sh FILE`. Exits 0 and prints the IMAGECACHE partition size when FILE is a fixed VHD (last 512 bytes are a footer starting with `conectix` and disk type 2), `(size - 512)` is a multiple of 1048576, and the GPT has a partition named `IMAGECACHE`. Otherwise exits 1 with one line per failed property.

- [ ] **Step 1: Write the failing tests**

The test builds its own fixtures in a temp dir: a 64 MiB raw file partitioned with `sfdisk` (GPT, one partition named `IMAGECACHE`), converted with `qemu-img convert -O vpc -o subformat=fixed,force_size`. Variants: partition named `OTHER`; `subformat=dynamic`; a fixed VHD of 64 MiB + 512 KiB.

```bash
scripts/check-vhd.sh "$T/good.vhd" || fail "good VHD rejected"
assert_fails "no IMAGECACHE" scripts/check-vhd.sh "$T/nocache.vhd"
assert_contains "$OUTPUT" "IMAGECACHE" "names the missing partition"
assert_fails "dynamic VHD" scripts/check-vhd.sh "$T/dynamic.vhd"
assert_contains "$OUTPUT" "fixed" "names the format problem"
assert_fails "unaligned" scripts/check-vhd.sh "$T/unaligned.vhd"
assert_contains "$OUTPUT" "1 MiB" "names the alignment problem"
assert_fails "missing file" scripts/check-vhd.sh "$T/nope.vhd"
```

- [ ] **Step 2: Run and see them fail.** Run: `make test`. Expected: FAIL.
- [ ] **Step 3: Implement `scripts/check-vhd.sh`.** Read the footer with `tail -c 512`; list partitions with `sfdisk --json` (a fixed VHD is the raw disk plus the footer, so `sfdisk` reads it directly).
- [ ] **Step 4: Run the tests.** Run: `make test`. Expected: PASS.
- [ ] **Step 5: Commit.** `git add -A && git commit -m "feat: verify VHD format, alignment and cache partition"`

---

### Task 4: Image build

**Files:**
- Create: `scripts/build.sh`
- Modify: `Makefile` (add `build`)
- Test: `tests/test_build_guard.sh`, `tests/docker/test_build.sh`

**Interfaces:**
- Consumes: `scripts/image-list.sh`, `scripts/check-vhd.sh`, `talosctl_c`, `version`.
- Produces: `scripts/build.sh [--images FILE]`, also `make build`. Writes `_out/images.txt` (the list used) and `_out/azure-amd64.vhd`. Removes `_out/image-cache.oci` and `_out/azure-amd64.vhd.zst` once the next step has consumed them. Honours `DOCKER_CONFIG` (default `~/.docker`): if `config.json` exists there it is mounted read-only into the cache-create container; if it contains `credsStore` or `credHelpers` the build stops before pulling.

- [ ] **Step 1: Write the failing guard test (review focus 4)**

`tests/test_build_guard.sh`, no Docker needed:

```bash
d=$(mktemp -d); echo '{"credsStore":"desktop"}' > "$d/config.json"
DOCKER_CONFIG=$d assert_fails "credential helper rejected" scripts/build.sh
assert_contains "$OUTPUT" "auths" "message says plain auths entries are required"
```

- [ ] **Step 2: Write the failing build test**

`tests/docker/test_build.sh`:

```bash
scripts/build.sh || fail "build failed"
scripts/check-vhd.sh _out/azure-amd64.vhd || fail "VHD check failed"
assert_contains "$(cat _out/images.txt)" "docker.io/library/nginx:1.29-alpine" "list recorded"
[[ ! -e _out/image-cache.oci && ! -e _out/azure-amd64.vhd.zst ]] || fail "intermediates left behind"
# nothing credential-shaped in the output directory
assert_eq "" "$(find _out -name 'config.json' -o -name '.docker*')" "no docker config in _out"
```

- [ ] **Step 3: Run and see them fail.** Run: `make test && make test-docker`. Expected: both FAIL.

- [ ] **Step 4: Implement `scripts/build.sh`**

Use the commands in the spec's "What is already proven". The imager runs `--privileged -v /dev:/dev` and writes its output as root, so fix ownership of `_out` afterwards with a container (`docker run --rm -v ... chown`), not `sudo`. Pass `--arch amd64`. Build the cache into `_out/image-cache.oci`.

- [ ] **Step 5: Run the tests.** Run: `make test && make test-docker`. Expected: PASS. The build takes several minutes.
- [ ] **Step 5a: Measure a full-size build.** Write a throwaway list of public images totalling about 5 GB (outside the repo), run `scripts/build.sh --images <that file>`, and record three numbers for the README: peak size of `_out/` during the build, the final VHD's virtual size, and the wall-clock time. If peak use exceeds 14 GB, note it for Task 9, which must free that much on the runner. Do not commit the list.
- [ ] **Step 6: Commit.** `git add -A && git commit -m "feat: build the Azure Talos image with an embedded image cache"`

---

### Task 5: Terraform module

**Files:**
- Create: `modules/talos-single-node/versions.tf`, `variables.tf`, `main.tf`, `patches.tf`, `outputs.tf`
- Create: `modules/talos-single-node/patches/image-cache.yaml`, `node.yaml`, `network.yaml`, `storage.yaml`, `kubelet.yaml`
- Test: `modules/talos-single-node/tests/module.tftest.hcl`, `tests/docker/test_patches.sh`
- Modify: `Makefile` (add `test-tf`)

**Interfaces:**
- Consumes: `versions.json` (via `jsondecode(file("${path.module}/../../versions.json"))`), `manifests/*.yaml` from Task 1.
- Produces, variables:

| Name | Type | Default | Meaning |
|---|---|---|---|
| `cluster_name` | string | required | Cluster name. |
| `cluster_endpoint` | string | required | `https://<name-or-ip>:6443`. Must be known before the VM exists. |
| `node` | string | required | Address the Talos API is reached on. |
| `node_internal_ip` | string | required | The VM's private IP, used by the health check. |
| `vm_id` | string | required | VM resource ID. A change re-runs the bring-up. |
| `cert_sans` | list(string) | `[]` | Extra names for the API server and Talos API certificates. |
| `config_patches` | list(string) | `[]` | Extra patches, applied last. |
| `wait_for_health` | bool | `true` | Run the health check before returning the kubeconfig. |
| `talos_version` | string | `null` | Defaults to `versions.json`. |
| `kubernetes_version` | string | `null` | Defaults to `versions.json`. |

- Produces, outputs: `custom_data` (base64, sensitive, ready for `azurerm_linux_virtual_machine.custom_data`), `kubeconfig` (sensitive, depends on the health check), `talosconfig` (sensitive), `image_version` (string from `versions.json`).
- Produces: `make test-tf` runs `terraform fmt -check -recursive`, then `init -backend=false`, `validate` and `test` in the module, with `terraform` and again with `tofu`.

Resource shape, as named in the spec's "Sequence": `talos_machine_secrets.this`; `data.talos_machine_configuration.base` (no inline manifests; `docs = false`, `examples = false`) and `data.talos_machine_configuration.full` (base patches plus three `KubeInlineManifestConfig` documents built with `yamlencode` from `file()` of each manifest); `terraform_data.vm` with `triggers_replace = var.vm_id`; `talos_machine_configuration_apply.this`, `talos_machine_bootstrap.this`, `talos_cluster_kubeconfig.this`, each with `replace_triggered_by = [terraform_data.vm]`; `terraform_data.custom_data_size`, which carries the size precondition; `data.talos_cluster_health.this` with `count = var.wait_for_health ? 1 : 0`.

- [ ] **Step 1: Pin the provider**

Find the latest `siderolabs/talos` provider release (`gh api repos/siderolabs/terraform-provider-talos/releases/latest --jq .tag_name`), confirm in its changelog that it supports Talos v1.14 config documents, and pin it with `~>` in `versions.tf`.

- [ ] **Step 2: Write the static patch files**

One file per concern, each holding the documents listed in the spec's "Machine config patches". `kubelet.yaml` holds whatever kubelet setting the Talos metrics-server guide (read in Task 1) requires, in its v1.14 form. `storage.yaml` is a `UserVolumeConfig` named `local-path-provisioner` with `volumeType: directory`.

- [ ] **Step 3: Write the failing patch validation test**

`tests/docker/test_patches.sh` proves the documents are valid for Talos v1.14.7 without Terraform:

```bash
P=modules/talos-single-node
args=(); for f in $P/patches/*.yaml; do args+=(--config-patch "@$f"); done
for m in cilium local-path-provisioner metrics-server; do
  { printf 'apiVersion: v1alpha1\nkind: KubeInlineManifestConfig\nname: %s\nmanifest: |\n' "$m"
    sed 's/^/  /' "$P/manifests/$m.yaml"; } > "$T/inline-$m.yaml"
  args+=(--config-patch "@$T/inline-$m.yaml")
done
talosctl_c gen config test https://test.example:6443 --output-types controlplane \
  --output "$T/cp.yaml" "${args[@]}" || fail "patches rejected by talosctl gen config"
talosctl_c validate --config "$T/cp.yaml" --mode cloud || fail "config invalid for cloud mode"
cp=$(cat "$T/cp.yaml")
assert_contains "$cp" "kind: ImageCacheConfig" "image cache document present"
assert_not_contains "$cp" "node-role.kubernetes.io/control-plane" "control-plane taint removed"
assert_not_contains "$cp" "exclude-from-external-load-balancers" "LB exclusion label removed"
assert_not_contains "$cp" "KubeFlannelCNIConfig" "flannel removed"
```

If the last three assertions cannot hold because v1.14 renders removals differently, replace each with an assertion on what the rendered config does show, and say so in the commit message.

- [ ] **Step 4: Run it.** Run: `make test-docker`. Expected: PASS once the patch files are right. Fix the patch files, not the test, until `gen config` and `validate` accept them.

- [ ] **Step 5: Write the failing module tests**

`modules/talos-single-node/tests/module.tftest.hcl`. The secrets resource and both config data sources run for real (they need no network). Everything that talks to a node is overridden: `override_resource` for `talos_machine_configuration_apply.this`, `talos_machine_bootstrap.this`, `talos_cluster_kubeconfig.this` (give `kubeconfig_raw` a value), and `override_data` for `data.talos_cluster_health.this`.

```hcl
variables {
  cluster_name     = "test"
  cluster_endpoint = "https://test.example:6443"
  node             = "203.0.113.10"
  node_internal_ip = "10.0.0.4"
  vm_id            = "vm-a"
  cert_sans        = ["test.example", "203.0.113.10"]
}

run "base_config_is_custom_data" {
  command = apply
  assert {
    condition     = strcontains(base64decode(output.custom_data), "kind: ImageCacheConfig")
    error_message = "custom-data must enable the image cache"
  }
  assert {
    condition     = !strcontains(base64decode(output.custom_data), "KubeInlineManifestConfig")
    error_message = "add-on manifests must not be in custom-data"
  }
  assert {
    condition     = strcontains(base64decode(output.custom_data), "test.example")
    error_message = "cert SANs must be in the config"
  }
  assert {
    condition     = length(base64decode(output.custom_data)) <= 49152
    error_message = "base config must fit the custom-data budget"
  }
  assert {
    condition     = strcontains(data.talos_machine_configuration.full.machine_configuration, "name: cilium")
    error_message = "the pushed config must carry the Cilium manifest"
  }
  assert {
    condition     = talos_machine_configuration_apply.this.node == "203.0.113.10"
    error_message = "apply targets var.node"
  }
  assert {
    condition     = output.image_version == jsondecode(file("${path.module}/../../versions.json")).image_version
    error_message = "image_version comes from versions.json"
  }
}

# review focus 3
run "oversized_custom_data_fails" {
  command = plan
  variables {
    config_patches = [yamlencode({ machine = { nodeAnnotations = { pad = join("", [for i in range(60000) : "x"]) } } })]
  }
  expect_failures = [terraform_data.custom_data_size]
}

run "health_check_can_be_skipped" {
  command = apply
  variables { wait_for_health = false }
  assert {
    condition     = length(data.talos_cluster_health.this) == 0
    error_message = "health check must be optional"
  }
}
```

The size check lives on `terraform_data.custom_data_size` as a `precondition` whose `error_message` states the 49152-byte budget and the actual size. If a precondition on unknown-at-plan values cannot fail under `command = plan`, switch that run to `command = apply`; the expectation stays.

- [ ] **Step 6: Run and see them fail.** Run: `make test-tf`. Expected: FAIL, no configuration.
- [ ] **Step 7: Implement the module** to the shape above.
- [ ] **Step 8: Run the tests.** Run: `make test-tf`. Expected: PASS under both `terraform` and `tofu`.
- [ ] **Step 9: Commit.** `git add -A && git commit -m "feat: add Terraform module for single-node Talos bring-up"`

---

### Task 6: Example root

**Files:**
- Create: `examples/azure-vm/versions.tf`, `variables.tf`, `main.tf`, `outputs.tf`, `README.md`
- Modify: `Makefile` (`test-tf` also validates this directory)

**Interfaces:**
- Consumes: module variables and outputs from Task 5; gallery names from Task 7's outputs, passed as variables.
- Produces: a root with variables `location`, `resource_group_name`, `name`, `admin_cidr`, `gallery_image_definition_id`, `vm_size` (default `Standard_D4s_v5`), `os_disk_size_gb` (default `64`); outputs `kubeconfig` (sensitive), `talosconfig` (sensitive), `public_ip`.

Decisions the implementer cannot derive:

- The image is `"${var.gallery_image_definition_id}/versions/${module.talos.image_version}"`.
- `cluster_endpoint` is built from a static Standard public IP created before the VM, so the module's `custom_data` has no dependency on the VM.
- The VM sets `custom_data = module.talos.custom_data` and `lifecycle { ignore_changes = [custom_data] }`.
- `azurerm_linux_virtual_machine` demands an admin credential. Talos ignores it. Satisfy it with a generated throwaway SSH key and say so in a comment.
- `provision_vm_agent = false` and `allow_extension_operations = false`.
- The NSG allows 50000 and 6443 from `var.admin_cidr` only.

- [ ] **Step 1: Extend `make test-tf`** to run `fmt -check`, `init -backend=false` and `validate` in `examples/azure-vm`. Run it. Expected: FAIL, directory empty.
- [ ] **Step 2: Write the example.**
- [ ] **Step 3: Run `make test-tf`.** Expected: PASS.
- [ ] **Step 4: Commit.** `git add -A && git commit -m "feat: add example Azure VM root using the module"`

---

### Task 7: One-time publishing resources

**Files:**
- Create: `infra/image-publishing/versions.tf`, `variables.tf`, `main.tf`, `outputs.tf`, `README.md`
- Modify: `Makefile` (`test-tf` also validates this directory)

**Interfaces:**
- Produces: variables `location`, `resource_group_name`, `storage_account_name`, `gallery_name`, `image_definition_name` (default `talos-azure-base`), `github_repository` (`org/repo`), `github_environment` (default `publish`).
- Produces: outputs `client_id`, `tenant_id`, `subscription_id`, `storage_account_name`, `storage_container_name`, `gallery_name`, `image_definition_name`, `gallery_image_definition_id`, `resource_group_name`. These are exactly what Task 8's script and Task 9's workflow consume.

Decisions the implementer cannot derive:

- A dedicated resource group holds everything.
- The image definition is Linux, x64, `hyper_v_generation = "V2"`, generalized, with no Trusted Launch or confidential VM settings.
- The CI identity is a user-assigned managed identity with a federated credential. The subject is `repo:${var.github_repository}:environment:${var.github_environment}`, because federated credentials cannot match tag patterns.
- Roles for that identity: `Contributor` on the resource group and `Storage Blob Data Contributor` on the storage account.
- The storage container is private.

- [ ] **Step 1: Extend `make test-tf`** for this directory. Run it. Expected: FAIL.
- [ ] **Step 2: Write the configuration and a short README** stating that the owner applies it once and then copies the outputs into the GitHub environment's variables.
- [ ] **Step 3: Run `make test-tf`.** Expected: PASS. Do not apply.
- [ ] **Step 4: Commit.** `git add -A && git commit -m "feat: add one-time Azure resources for image publishing"`

---

### Task 8: Publish script

**Files:**
- Create: `scripts/publish.sh`
- Modify: `Makefile` (add `publish`)
- Test: `tests/test_publish.sh`

**Interfaces:**
- Consumes: `_out/azure-amd64.vhd`, `scripts/check-vhd.sh`, `version image_version`.
- Produces: `scripts/publish.sh [--dry-run] VERSION`. VERSION may carry a leading `v`. Reads `AZURE_RESOURCE_GROUP`, `AZURE_STORAGE_ACCOUNT`, `AZURE_STORAGE_CONTAINER`, `AZURE_GALLERY_NAME`, `AZURE_IMAGE_DEFINITION`, `AZURE_LOCATION`. Order of work: validate inputs, check the VHD, stop if the gallery version already exists, upload `talos-azure-base-<version>.vhd` as a page blob, create the gallery image version from the blob. With `--dry-run` it prints each `az`/`azcopy` command instead of running it and makes no network call.

- [ ] **Step 1: Write the failing tests**

All tests use `--dry-run` and a fixture VHD built as in Task 3, placed at `_out/azure-amd64.vhd` (back up and restore any real one).

```bash
V=$(version image_version)
out=$(env "${AZ_ENV[@]}" scripts/publish.sh --dry-run "v$V") || fail "valid publish rejected"
assert_contains "$out" "--blob-type PageBlob" "uploads a page blob"
assert_contains "$out" "talos-azure-base-$V.vhd" "blob named after the version"
assert_contains "$out" "az sig image-version create" "creates the gallery version"
assert_contains "$out" "--gallery-image-version $V" "version has no leading v"
assert_contains "$out" "--os-vhd-uri" "sourced from the blob"

# review focus 2
assert_fails "tag disagrees with versions.json" env "${AZ_ENV[@]}" scripts/publish.sh --dry-run v9.9.9
assert_contains "$OUTPUT" "versions.json" "says where the mismatch is"
assert_not_contains "$OUTPUT" "azcopy" "nothing is uploaded on a mismatch"
assert_fails "not three numbers" env "${AZ_ENV[@]}" scripts/publish.sh --dry-run v1.2
assert_fails "missing env" env -u AZURE_GALLERY_NAME scripts/publish.sh --dry-run "v$V"
assert_contains "$OUTPUT" "AZURE_GALLERY_NAME" "names the missing variable"
rm _out/azure-amd64.vhd
assert_fails "no VHD" env "${AZ_ENV[@]}" scripts/publish.sh --dry-run "v$V"
```

- [ ] **Step 2: Run and see them fail.** Run: `make test`. Expected: FAIL.
- [ ] **Step 3: Implement `scripts/publish.sh`.** Upload with `azcopy copy ... --blob-type PageBlob`, authenticated by the existing `az login` (`AZCOPY_AUTO_LOGIN_TYPE=AZCLI`). Create the version with `az sig image-version create --os-vhd-storage-account <account id> --os-vhd-uri <blob url> --target-regions "$AZURE_LOCATION"`.
- [ ] **Step 4: Run the tests.** Run: `make test`. Expected: PASS.
- [ ] **Step 5: Commit.** `git add -A && git commit -m "feat: publish the image to blob storage and the compute gallery"`

---

### Task 9: GitHub Actions

**Files:**
- Create: `.github/workflows/ci.yml`, `.github/workflows/publish.yml`

**Interfaces:**
- Consumes: `make test`, `make test-docker`, `make test-tf`, `make build`, `make publish`; the output names from Task 7 as GitHub environment variables of the same names in upper case with an `AZURE_` prefix where Task 8 expects one, plus `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`.

Decisions the implementer cannot derive:

- `ci.yml` runs on pull requests and pushes to `main`. Jobs: `unit` (`make test`), `terraform` (`make test-tf`, with both `terraform` and `tofu` installed), `image` (`make test-docker`, which includes the full build). It publishes nothing and needs no Azure access.
- `publish.yml` runs on tags `v*` and on `workflow_dispatch` with a `version` input. It uses `environment: publish` and `permissions: id-token: write, contents: read`, logs in with `azure/login` using OIDC, then runs `make build` and `make publish VERSION=<tag or input>`.
- Both image jobs free runner disk space first (remove preinstalled toolchains the build does not use) and install `qemu-utils` and `zstd`.
- Registry credentials for private images: an optional step that runs `docker/login-action` for each registry listed in a repository variable. Leave it commented with one worked example, because the list of private registries is the owner's.
- Pin every action to a full commit SHA with the version in a trailing comment.

- [ ] **Step 1: Write both workflows.**
- [ ] **Step 2: Lint them.** Run: `docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:latest -color`. Expected: no findings.
- [ ] **Step 3: Commit.** `git add -A && git commit -m "ci: build on pull requests and publish on tags"`

---

### Task 10: README and the Azure checklist

**Files:**
- Create: `README.md`

**Interfaces:**
- Consumes: every earlier task's entry points and names.

- [ ] **Step 1: Write `README.md`** with these sections, in this order. Take the content from the spec; do not restate the design rationale.

1. What this is (three sentences).
2. Add an image: edit `images.yaml`, the reference rules, private registry credentials.
3. Build locally: prerequisites, `make build`, what lands in `_out/`, and the full-size build figures measured in Task 4.
4. Versions and releases: `versions.json`, bump `image_version`, run `make render` after changing an add-on version, tag `vX.Y.Z`. One tag covers the image and the module.
5. One-time Azure setup: apply `infra/image-publishing`, copy outputs into the `publish` environment.
6. Use the module: a minimal call, the inputs and outputs table from Task 5, the `custom_data` plus `ignore_changes` wiring, picking the image version from `module.<name>.image_version`, ports 50000 and 6443.
7. What the cluster gives you: `LoadBalancer` services on the node address, the `local-path` default storage class on the OS disk, metrics-server.
8. Pod security: namespaces needing privileged pods must carry `pod-security.kubernetes.io/enforce: privileged`. Something that ran on k3s can be rejected here.
9. Deploy the platform: `zarf package deploy --connected` with the module's kubeconfig.
10. Replacing and changing: new version means a new VM; add-ons do not update in place; volumes are lost with the VM.
11. **Not yet verified in Azure.** State plainly that the image boot and the module have not run in Azure. Then the checklist from the spec's "How we will know it works" (the Azure half) as checkboxes with the exact command for each, followed by the spec's "Things to verify during the build" items that are still open.

- [ ] **Step 2: Check every command in the README.** Each `make` target and script named exists and each flag matches its script's usage. Run: `make test`. Expected: PASS.
- [ ] **Step 3: Commit.** `git add -A && git commit -m "docs: add README and Azure verification checklist"`

---

## Out of this plan

These need an Azure subscription and are the owner's to run, using the README checklist: applying `infra/image-publishing`, the first real publish, booting a VM, and every check in the spec's Azure list. Until they pass, the following remain unproven: the image booting as Gen2, cache hits on a live node, pushing add-on manifests to a configured node before bootstrap, the health check inputs, and `--os-vhd-uri` accepting the uploaded blob.
