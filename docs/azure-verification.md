# Verify in Azure

The checklist that proves, in Azure, what has so far been checked only
offline or in the local VM. Work through it in order on the first real
deployment, tick what passes, and write down what does not.

## Where things stand

- **Local QEMU VM:** the image boots and becomes a working cluster with the
  module's patches and manifests ([local-vm-test.md](local-vm-test.md)).
- **Azure test node:** the image built from this commit (`nix build .#vhd`:
  73 images, Talos v1.14.7) booted in Azure on 2026-12-19 as a one-off node
  made by `nix run .#azure-test -- up`. It booted Gen2 with security type
  Standard from a managed-disk image, read its machine config from custom
  data, was configured over the Talos API and bootstrapped, and returned a
  kubeconfig. That node was configured by `scripts/talos-config.sh`, which
  repeats what the module does, not by the Terraform module, and its image
  did not go through the gallery.
- **Not run yet:** publishing to the gallery, the two GitHub workflows, and
  the Terraform module against a node. Everything those touch was checked
  only offline: `terraform validate` and module tests with overridden
  resources under Terraform and OpenTofu, a dry run of the publish script,
  and validation of the machine config with `talosctl`. Treat the first run
  as a test.

`nix develop` puts the pinned `talosctl` (the `talos` version in
`versions.json`) on your `PATH`.

From "First VM" on, the commands assume the example root,
`examples/azure-vm`, and are run from that directory with `talosctl` and
`kubectl` installed. Placeholders: `<publish-rg>` and `<gallery>` are the
`resource_group_name` and `gallery_name` outputs of `infra/image-publishing`;
`<rg>`, `<name>` and `<admin_cidr>` are the example's variables of those
names. The example's private node address is `10.0.1.10`. The image
definition is `talos-azure-base` unless you changed `image_definition_name`.

## One-time setup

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

## First publish

- [ ] **Nix builds on a GitHub runner.** Open a pull request and watch the
  `ci` workflow. Pass: the `check` job is green. That proves three things no
  run has shown yet: Nix installs on the runner, the build sandbox can start
  bubblewrap after the "Allow user namespaces" step, and the test image
  builds within the runner's disk. If the image step fails with
  `bwrap: setting up uid map: Permission denied`, the AppArmor setting did
  not take.
- [ ] **A full-size build fits the runner.** In the publish run below, the
  "Free disk space" step passes its floor and `nix build .#vhd` finishes. If
  the disk fills, use a larger runner or a Nix binary cache ([CI and caching](../README.md#ci-and-caching)).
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

## First VM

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

## Cluster checks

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

## Zarf deploy

- [ ] **`zarf package deploy --connected` leaves image references alone.**
  Deploy one platform package as in
  [Deploy the platform](../README.md#deploy-the-platform), then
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

## Still open from the design

These items from the design's "Things to verify during the build" could not
be settled without Azure. All but the "latest" form are covered by a checkbox
above:

- Applying the add-on manifests to an already-configured node, before
  bootstrap, works through the Terraform provider and needs no reboot.
- The `azurerm` form for "latest image version" (image definition ID with no
  `/versions/...`) is untested; the recommended form pins
  `module.talos.image_version`.
- `azcopy` handles the sparse fixed VHD efficiently.
- The `tag@digest` references the Cilium chart uses show as cache hits.
  (`cache-create` accepts them; the build proves that.)
- Whether images are copied from `IMAGECACHE` into containerd's store.
- `zarf package deploy --connected` leaves image references untouched.

Settled by the Azure test node: the image boots as Gen2 with security type
Standard and reads its custom data.

Settled offline: the base config is about 11.6 KB against the 48 KiB budget;
the provider is `siderolabs/talos ~> 0.12.0`; metrics-server follows the
current Talos guide (`KubeletConfig` with `serverTLSBootstrap: true` and
kubelet-serving-cert-approver).
