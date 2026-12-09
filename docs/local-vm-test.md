# Test the image in a local VM

This boots the built image in QEMU on a Linux machine with KVM and turns it
into a single-node cluster by hand, with `talosctl` instead of the Terraform
module. It needs no Azure subscription. Use it to check an image, an add-on
change or a platform deploy before anything is published.

The VM gets its first machine config the way an Azure VM does: Talos runs
with `talos.platform=azure` and reads custom data from an `ovf-env.xml` file
on a provisioning CD. QEMU presents that CD; everything after that is the same
sequence the module runs (push the full config, bootstrap, fetch a
kubeconfig).

## What it covers and what it does not

Covered: the image boots, reads custom data, serves images from the image
cache, and the module's patches and add-on manifests give a working cluster
(Cilium, `LoadBalancer` on the node address, `local-path`, metrics-server,
pod security defaults). A platform package can be deployed on top.

Not covered:

- Azure itself: Gen2 boot on Hyper-V, the gallery, the wire server, real
  network addresses. Section 11 of the [README](../README.md) is still the
  checklist for those.
- The Terraform module and provider. The steps below repeat by hand what the
  module does.
- Anything that needs the node to be reachable from the internet. The VM sits
  behind QEMU's user-mode network. Let's Encrypt HTTP-01 certificates cannot
  be issued, so components that wait for such a certificate never become
  ready.

## Requirements

- Linux with KVM (`/dev/kvm` readable and writable by you) and Nix.
- About 9 GB of disk for the bare cluster; the disk grows with what you
  deploy.
- Free memory for the VM: 6 GB is enough for the bare cluster, 12 GB for a
  full platform deploy.

QEMU, the UEFI firmware, `genisoimage`, `talosctl` and `kubectl` all come
from the flake's pinned nixpkgs, so nothing else has to be installed.

## 1. Tools and working directory

Run everything from the repository root, in one shell. The first command
opens a shell with the tools; the rest of this page assumes you stay in it.

```sh
nix shell --inputs-from . .#talosctl nixpkgs#qemu_kvm nixpkgs#cdrkit nixpkgs#kubectl nixpkgs#jq
```

```sh
R=$PWD
V=$R/_out/vmtest
mkdir -p "$V/cd"
nix build .#vhd --out-link "$V/image"
FW=$(nix build --inputs-from . nixpkgs#OVMF.fd --no-link --print-out-paths)
cd "$V"
export TALOSCONFIG=$V/talosconfig KUBECONFIG=$V/kubeconfig
```

`_out/` is git-ignored. The directory will hold the cluster's secrets, so do
not copy it anywhere. To test the small public image list instead of
`images.nix`, build `.#vhd-test`.

## 2. Machine config

Two configs are generated from the same secrets, as in the module:

- `base.yaml`: the module's patches, without the add-on manifests. It is
  small enough for custom data and is what the node boots with.
- `full.yaml`: `base.yaml` plus Cilium, local-path-provisioner and
  metrics-server as inline manifests. It is pushed over the Talos API before
  bootstrap.

The extra patch adds `127.0.0.1` to the certificates, because the node is
reached through port forwards on localhost.

```sh
talosctl gen secrets -o secrets.yaml

cat > san.yaml <<'EOF'
machine:
  certSANs:
    - 127.0.0.1
---
apiVersion: v1alpha1
kind: KubeAPIServerConfig
certExtraSANs:
  - 127.0.0.1
EOF

patches=()
for f in "$R"/modules/talos-single-node/patches/*.yaml; do
  patches+=(--config-patch "@$f")
done
patches+=(--config-patch @san.yaml)

manifests=()
for m in cilium local-path-provisioner metrics-server; do
  {
    printf 'apiVersion: v1alpha1\nkind: KubeInlineManifestConfig\nname: %s\nmanifest: |\n' "$m"
    sed 's/^/  /' "$R/modules/talos-single-node/manifests/$m.yaml"
  } > "inline-$m.yaml"
  manifests+=(--config-patch "@inline-$m.yaml")
done

gen() {
  talosctl gen config vmtest https://127.0.0.1:6443 \
    --with-secrets secrets.yaml \
    --kubernetes-version "$(jq -r .kubernetes "$R/versions.json")" \
    --with-docs=false --with-examples=false --force "$@"
}
gen --output-types controlplane --output base.yaml "${patches[@]}"
gen --output-types controlplane --output full.yaml "${patches[@]}" "${manifests[@]}"
gen --output-types talosconfig --output talosconfig
talosctl config endpoint 127.0.0.1
talosctl config node 127.0.0.1
talosctl validate --config base.yaml --mode cloud
```

## 3. Provisioning CD

Azure hands custom data to a new VM in `ovf-env.xml` on a UDF-formatted CD.
This builds the same thing with `base.yaml` as the custom data.

```sh
cat > cd/ovf-env.xml <<EOF
<?xml version="1.0" encoding="utf-8"?>
<Environment xmlns="http://schemas.dmtf.org/ovf/environment/1" xmlns:oe="http://schemas.dmtf.org/ovf/environment/1" xmlns:wa="http://schemas.microsoft.com/windowsazure" xmlns:i="http://www.w3.org/2001/XMLSchema-instance">
  <wa:ProvisioningSection>
    <wa:Version>1.0</wa:Version>
    <LinuxProvisioningConfigurationSet xmlns="http://schemas.microsoft.com/windowsazure" xmlns:i="http://www.w3.org/2001/XMLSchema-instance">
      <ConfigurationSetType>LinuxProvisioningConfiguration</ConfigurationSetType>
      <HostName>vmtest</HostName>
      <UserName>talos</UserName>
      <DisableSshPasswordAuthentication>true</DisableSshPasswordAuthentication>
      <CustomData>$(base64 -w0 base.yaml)</CustomData>
    </LinuxProvisioningConfigurationSet>
  </wa:ProvisioningSection>
</Environment>
EOF
genisoimage -quiet -udf -V PROVISION -o provision.iso cd
```

## 4. Disk and boot

The disk is a copy-on-write overlay on the built VHD, so the image in the Nix
store is never changed and a reset is cheap. The overlay's size (60 GB here)
is the VM's disk size; Talos grows its data partition to fill it on first
boot.

```sh
qemu-img create -q -f qcow2 -b "$(readlink -f image)/azure-amd64.vhd" -F vpc disk.qcow2 60G
install -m 644 "$FW/FV/OVMF_VARS.fd" vars.fd

qemu-system-x86_64 -name talos-vmtest -machine q35,accel=kvm -cpu host -smp 4 -m 12288 \
  -drive if=pflash,format=raw,readonly=on,file="$FW/FV/OVMF_CODE.fd" \
  -drive if=pflash,format=raw,file="$V/vars.fd" \
  -device virtio-scsi-pci,id=scsi0 \
  -drive if=none,id=os,file="$V/disk.qcow2",format=qcow2,discard=unmap \
  -device scsi-hd,drive=os,bus=scsi0.0 \
  -drive if=none,id=cd,file="$V/provision.iso",format=raw,media=cdrom,readonly=on \
  -device scsi-cd,drive=cd,bus=scsi0.0 \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:50000-:50000,hostfwd=tcp:127.0.0.1:6443-:6443,hostfwd=tcp:127.0.0.1:8080-:80,hostfwd=tcp:127.0.0.1:8443-:443 \
  -device virtio-net-pci,netdev=n0 \
  -display none -serial "file:$V/serial.log" \
  -monitor "unix:$V/monitor.sock,server,nowait" -pidfile "$V/qemu.pid" -daemonize
```

The VM runs in the background with 4 CPUs and 12 GB of memory. Its console
goes to `serial.log`. The forwards are:

| Host | VM | Use |
| --- | --- | --- |
| `127.0.0.1:50000` | 50000 | Talos API |
| `127.0.0.1:6443` | 6443 | Kubernetes API |
| `127.0.0.1:8080` | 80 | HTTP ingress |
| `127.0.0.1:8443` | 443 | HTTPS ingress |

Ports 80 and 443 are forwarded to 8080 and 8443 because an unprivileged
process cannot bind ports below 1024. To use the real ports, run
`sudo sysctl -w net.ipv4.ip_unprivileged_port_start=80` first and change the
two forwards to `:80-:80` and `:443-:443`.

## 5. Configure and bootstrap

On the first boot Talos reads the custom data from the CD and then waits
about three minutes for the Azure wire server, which does not exist here,
before it carries on. Later boots of the same disk skip that wait.

```sh
until talosctl version >/dev/null 2>&1; do sleep 5; done
talosctl apply-config --file full.yaml
talosctl bootstrap
talosctl kubeconfig --force "$KUBECONFIG"
until kubectl get nodes 2>/dev/null | grep -q ' Ready'; do sleep 5; done
kubectl wait --for=condition=Ready pods --all -A --timeout=300s
kubectl get nodes
kubectl get pods -A
```

`apply-config` reports that the config was applied without a reboot. The node
is `Ready` about a minute after the bootstrap call, and the pods follow within
another minute. There are 11: Cilium, its Envoy and its operator, CoreDNS
(two), the API server, controller manager and scheduler,
local-path-provisioner, metrics-server and kubelet-serving-cert-approver.

## 6. Checks

The cluster checks in section 11 of the [README](../README.md#cluster-checks)
apply as they are; `TALOSCONFIG` and `KUBECONFIG` already point at this VM.
The quick ones:

```sh
talosctl logs registryd | grep -c -i -E 'warn|error'
kubectl get storageclass
kubectl top node
kubectl get csr
```

Pass: the first prints `0` (every pull so far was served from the image
cache), `local-path` is marked `(default)`, `kubectl top node` prints usage
figures, and the `kubelet-serving` request is `Approved,Issued`.

A `LoadBalancer` service gets the node's address, `10.0.2.15`, which exists
only inside the VM. Once something listens on ports 80 and 443 of the node,
it answers on the host through the forwards, for example
`curl http://127.0.0.1:8080/`. On the bare cluster nothing does.

To deploy a platform package, run `zarf package deploy` as in section 9 of
the README, in this shell or with `KUBECONFIG` pointing at
`_out/vmtest/kubeconfig`.

## 7. Stop, restart, reset, remove

Stop the VM. The disk keeps the cluster:

```sh
talosctl shutdown --wait=false
sleep 60
[ -f "$V/qemu.pid" ] && kill "$(cat "$V/qemu.pid")"
```

`talosctl shutdown` stops the node cleanly and QEMU exits with it, removing
`qemu.pid`. The bare cluster is down well within the minute. A node with many
pods can take longer; the last line ends QEMU if it is still running.

Start it again by repeating the `qemu-system-x86_64` command from step 4,
without the two lines before it. The node and its pods are ready again in
about a minute and a half, with everything that was deployed.

Reset to a fresh, unconfigured node with the same secrets and config: stop
the VM, then

```sh
rm -f disk.qcow2 vars.fd kubeconfig serial.log
```

and run steps 4 and 5 again. If the patches or manifests changed, run steps 2
and 3 again as well, keeping `secrets.yaml`.

Remove everything:

```sh
cd "$R" && rm -rf "$V"
```

## What the test has shown

Run on 2026-12-08 and 2026-12-09 against image version 0.1.0 (Talos v1.14.7,
Kubernetes v1.37.1), first with the host's QEMU and firmware. The steps
above were then run once more from an empty directory exactly as written,
with the Nix-provided tools and a 6 GB VM, through boot, bootstrap, the quick
checks, a restart and a stop.

- Talos reads the machine config from the `ovf-env.xml` custom data.
- Pushing the full config to the configured node before bootstrap works
  without a reboot (done with `talosctl`, not the Terraform provider).
- All system and add-on images came from the image cache: `registryd` served
  136 requests with no warnings or errors, including Cilium's `tag@digest`
  references.
- An image that is not in the cache is pulled from its registry.
- A `LoadBalancer` service got the node address and answered.
- `local-path` is the default storage class and a claim binds.
- `kubectl top node` works; the kubelet serving certificate request is
  approved.
- No pod security level is enforced by default; a namespace labelled
  `baseline` still refuses a pod that adds capabilities.
- The data partition grew to fill a 60 GB disk.
- A restarted VM has the node and all pods ready again in about a minute and
  a half.
- Linkerd runs once its chart sets `proxyInit.iptablesMode: nft` (README
  section 8). A full platform deploy reached 59 running pods in 6.7 GB of
  memory; only the components waiting for Let's Encrypt certificates did not
  become ready, as expected locally.
