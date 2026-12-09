# Test the image in a local VM

`nix run .#vm` runs the built image as a single-node cluster in a QEMU VM on
your own machine, with no Azure and no Terraform. Use it to check an image,
an add-on change or a platform deploy before anything is published.

```sh
task vm:up
```

That builds the image if needed, creates the VM, configures and bootstraps
it, and waits until every pod is ready: about five minutes the first time.
It ends by printing two `export` lines. Paste them, or run

```sh
eval "$(task vm:env)"
```

and `kubectl`, `talosctl` and `zarf` in that shell talk to the VM.

## Commands

Each task is a short name for the Nix command next to it.

| Task | Nix | What it does |
| --- | --- | --- |
| `task vm:up` | `nix run .#vm -- up` | Creates the VM if there is none, starts it and waits for the cluster. On a stopped VM it just starts it again, with everything that was deployed. |
| `task vm:down` | `nix run .#vm -- down` | Shuts the VM down. The disk keeps the cluster. |
| `task vm:reset` | `nix run .#vm -- reset` | Throws the node away and brings up a fresh one from the current image, patches and manifests, with the same cluster secrets. |
| `task vm:destroy` | `nix run .#vm -- destroy` | Stops the VM and deletes `_out/vmtest/`, secrets included. |
| `task vm:status` | `nix run .#vm -- status` | Says whether the VM exists and runs. |
| `task vm:env` | `nix run .#vm -- env` | Prints the `TALOSCONFIG` and `KUBECONFIG` exports and nothing else. |

Options of `up` and `reset`. With `task` they go after `--`, as in
`task vm:up -- --memory 6144`:

| Option | Default | Meaning |
| --- | --- | --- |
| `--memory MiB` | 12288 | VM memory. 6144 is enough for the bare cluster; a full platform deploy used 6.7 GB inside a 12 GB VM. |
| `--cpus N` | 4 | VM CPUs. |
| `--real-ports` | off | Forward host ports 80 and 443 instead of 8080 and 8443. Needs `sudo sysctl -w net.ipv4.ip_unprivileged_port_start=80` first. |
| `--disk SIZE` | 60G | Disk size of a new node. Ignored when the node already exists. |
| `--test-image` | off | Build a new node from `tests/images.nix` instead of `images.nix`. |

Memory, CPUs and ports are chosen each time the VM starts, so repeat them
when you start a stopped VM.

The VM is reached on localhost:

| Host | VM | Use |
| --- | --- | --- |
| `127.0.0.1:50000` | 50000 | Talos API |
| `127.0.0.1:6443` | 6443 | Kubernetes API |
| `127.0.0.1:8080` | 80 | HTTP ingress |
| `127.0.0.1:8443` | 443 | HTTPS ingress |

## Requirements

- Linux with KVM (`/dev/kvm` readable and writable by you) and Nix. QEMU, the
  UEFI firmware, `talosctl` and `kubectl` come from the flake.
- Free memory for the VM, and about 9 GB of disk for a platform deploy. The
  disk file only takes what the node has written.
- Host ports 50000, 6443, 8080 and 8443 free.

## What happens

[`scripts/vm.sh`](../scripts/vm.sh) does all of it, and its header explains
it. In short:

1. The image runs with `talos.platform=azure`, so on first boot it looks for
   Azure custom data: an `ovf-env.xml` file on a UDF-formatted CD. The script
   builds that CD with the base machine config in it, generated from the
   module's own patches.
2. The disk is a copy-on-write overlay on the VHD in the Nix store, so the
   built image is never changed and a reset is cheap.
3. After boot the script does what the Terraform module does: it pushes the
   full config (the base plus Cilium, local-path-provisioner and
   metrics-server as inline manifests), bootstraps and fetches a kubeconfig.

On a first boot Talos waits about three minutes for the Azure wire server,
which does not exist here, and then carries on. Later boots skip that.

Everything is kept in `_out/vmtest/`, which is git-ignored and holds the
cluster's secrets. `serial.log` there is the VM's console.

## What it covers and what it does not

Covered: the image boots, reads custom data, serves images from the image
cache, and the module's patches and add-on manifests give a working cluster
(Cilium, `LoadBalancer` on the node address, `local-path`, metrics-server,
pod security defaults). A platform package can be deployed on top.

Not covered:

- Azure itself: Gen2 boot on Hyper-V, the gallery, the wire server, real
  network addresses. Section 11 of the [README](../README.md) is still the
  checklist for those.
- The Terraform module and provider. The script repeats what the module
  does.
- Anything that needs the node to be reachable from the internet. The VM sits
  behind QEMU's user-mode network. Let's Encrypt HTTP-01 certificates cannot
  be issued, so components that wait for such a certificate never become
  ready.

## Checks

The cluster checks in section 11 of the [README](../README.md#cluster-checks)
apply as they are once the exports are set. The quick ones:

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
the README, in a shell with the exports set.

## What the test has shown

Run on 2026-12-08 and 2026-12-09 against image version 0.1.0 (Talos v1.14.7,
Kubernetes v1.37.1).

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
- A restarted VM has the node and its system pods ready again in about a
  minute and a half.
- Linkerd runs once its chart sets `proxyInit.iptablesMode: nft` (README
  section 8). A full platform deploy reached 59 running pods in 6.7 GB of
  memory; only the components waiting for Let's Encrypt certificates did not
  become ready, as expected locally.
