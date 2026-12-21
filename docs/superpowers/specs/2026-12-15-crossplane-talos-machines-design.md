# Talos machines on request, through Crossplane: design

Date: 2026-12-15
Status: approved 2026-12-16

**This is a tech demo.** It has to show the idea working end to end with what the owner can get today: one existing resource group and the owner's own Azure login. It fetches the machine code from the private GitHub repo from the start. It is designed so the remaining production pieces (a ready-made identity, a published image) slot in later as settings, but those are not built or tested here.

## Why this exists

Today a deployment is one Azure VM made by a Terraform pipeline (`../terraform-k8s-deployment`): the pipeline creates the VM, its network, firewall and DNS records, and cloud-init installs k3s and the platform. This repo already replaces the k3s part with a Talos image and a module that turns a VM into a single-node cluster.

The owner wants to stop running a pipeline per machine. Instead, a management cluster holds one resource per machine. Creating the resource, with nothing but a name, creates a Talos machine in Azure. Deleting it tears the machine down. The management cluster holds each machine's kubeconfig. Several machines exist at once and each is its own single-node cluster.

What runs on the machines afterwards (the platform deploy) is a later project. This one stops at "the machine is a healthy cluster and its kubeconfig is held".

## Goals

- One resource per machine in the management cluster. The name is the only required input.
- Creating it produces the Azure resources, a bootstrapped and healthy single-node Talos cluster, and a Secret with its kubeconfig.
- Deleting it removes everything that creating it made.
- Several machines can be created and deleted at the same time, each fully separate from the others.
- Everything lives inside one resource group that already exists. Nothing here creates a resource group, an identity or a role assignment.
- DNS needs no per-service names: one address record and one wildcard per machine.
- The firewall matches the old deployment's public ports, with the two admin APIs restricted.
- A machine is never changed after it is created. A new release affects only machines created after it.
- The management cluster is the same kind of cluster as the machines it creates.
- Every procedure is one command: a flake app with a task name.

## Non-goals

- Deploying anything onto the machines. That comes later and will use the held kubeconfig.
- Updating a machine in place: new image, new config, new size. Delete it and create a new one.
- Enforcing the 90-day lifetime. The expiry is a tag, as it is today. Nothing here deletes a machine on a date.
- Surviving the loss of the management cluster. If it is deleted, its machines are treated as gone too, and cleaning up after that is not this project's job.
- High availability or more than one node, for the machines or the management cluster.
- Separating tenants inside the management cluster. One team administers it and may read every machine's secrets.
- Creating the image gallery or a published image, and obtaining the Azure identity and its roles. Those are preconditions for production use and are somebody's ticket, not this project's work. Creating the GitHub repository is the owner's, and a precondition of the demo.
- Building or testing the production forms of the two settings that have a demo form here: Azure access and image. The design says what they are; the demo forms are what gets built.
- Replacing the old pipeline's deployment tracker (GitHub issues) or its GHCR and Zarf steps.
- Running without internet access from the management cluster.

## Anti-goals

These would make the result a failure even if it technically works.

- **A release or a settings change that replaces or reconfigures a running machine.** Machines hold data on their OS disk. Nothing short of deleting the machine's resource may replace its VM.
- **A machine that cannot be deleted.** Every state a machine can get stuck in must have a runnable way out, and deleting must work when the node itself is broken or unreachable.
- **Leftovers nobody can find.** Machines share a resource group, so deleting the group is not available as a sweep. After a delete that reported success nothing may remain, and after one that did not, what remains must be findable by the machine's name.
- **One broken machine stopping the others.** A machine that fails to create, or goes unreachable, must not block creating or deleting other machines for longer than minutes.
- **Touching anything in the resource group that this did not create.** The group is shared with other work.
- **Secrets in the repo or the Nix store.** Access tokens and anything else Azure hands out stay out of both.
- **Per-service DNS names maintained by hand.**

## What was decided in conversation

Decided by the owner:

- A custom resource in a management cluster, driven by Crossplane. A machine gets a name; deleting the resource tears the machine down.
- Each machine is its own cluster. Several exist at once.
- The kubeconfig of each machine is held automatically. What uses it comes later.
- Machines are always created fresh and live about 90 days. Updates are not a concern.
- The management cluster does not exist yet and will be almost identical to the machines.
- If the management cluster is deleted, all its machines go too, and that is not this project's worry.
- The repo will be hosted on GitHub and will be private.
- DNS and firewall follow `../terraform-k8s-deployment`, but with a wildcard CNAME instead of a record per service name.
- The summaries of DNS, firewall, tags and sizes under "The machine" below were played back and confirmed.
- **The design must work inside a single resource group, with roles and permissions that are provisioned beforehand, and a ready-made identity.** The owner cannot assign roles at subscription level; that takes a ticket.
- **No managed identity can be had for this build.** The owner's own credentials may be used instead.
- **This is a tech demo.** The gallery and a published image are not this project's worry now.
- **Machines' code is fetched from the private GitHub repo with a read-only token** (decided 2026-12-17, replacing a git server inside the management cluster).

Everything else is the designer's call. The calls that most affect the owner are listed under "Designer's calls" at the end.

## What is already proven

Two pieces of groundwork were done on 2026-12-14. Both are written up, with sources, in `docs/research/2026-12-14-crossplane-opentofu.md`. Read it before planning: its section 2 lists what bites, and its section 6 has the trial results. Where that note assumes a resource group per machine or a subscription-wide identity, this document overrides it.

**Why wrap OpenTofu instead of using Crossplane's own Azure resources.** The Talos half (secrets, config, bootstrap, kubeconfig) exists in this repo as a tested OpenTofu module. Two Crossplane providers for Talos exist and neither fits: one is cluster-scoped and marked work in progress, the other is a one-author v0.0.1. The Talos Cluster API providers moved to community maintenance in August 2026, and Sidero Labs now points declarative users at its Terraform provider, which this repo already uses.

**A trial on a throwaway local cluster** (Crossplane 2.5.0, provider-opentofu v1.1.4 and v1.2.0, a test module with no cloud resources, laid out like this repo, served by a git server inside the cluster) showed:

- A namespaced composite resource composes one namespaced `Workspace`; the machine was Ready in about 35 seconds and its outputs landed in a Secret named by the composition.
- Deleting runs the destroy and removes the Secret, the state and the lock.
- Fetching the module with `//subdir` in the address breaks `../../modules/...` and `../../versions.json`. Fetching the whole repo and setting `entrypoint` works.
- The provider runs one Workspace at a time by default. With `--max-reconcile-rate=5`, three 45-second applies finished in 53 seconds instead of 157.
- On v1.2.0, an apply that outlives the time limit reports an error, releases its lock and retries. On v1.1.4 it went silent with a stale lock. **Use v1.2.0 or later.**
- On v1.2.0, if the provider pod restarts during a machine's *first* apply, the Workspace sticks on `cannot determine creation result` and can be neither created nor deleted until an annotation is removed by hand. A long shutdown allowance did not prevent it. Removing the annotation and requesting a reconcile fixed it every time.
- With the plugin cache on (the default), a Workspace created while another is applying waits for that apply to finish. With the cache off it does not wait.
- A plain `kubectl delete` of the composite resource returns at once while the destroy still runs. `kubectl delete --cascade=foreground` waits for it.

Nothing in the trial touched Azure, the Talos provider or this repo's real module.

**The base in Azure.** `scripts/azure-test.sh` (commit `68874ff`) brings one test node up in an existing resource group with `az` alone: it uploads the VHD into a managed disk, makes a managed image from it, and creates the VM from that image with the same firewall ports as the old deployment. It does not use the gallery, the Terraform module or DNS. The README still lists the module and the gallery as never run in Azure.

## Preconditions

Not this project's work, but it cannot run without them. The README must list them, with the exact permissions to ask for.

For the demo:

- A resource group that exists, and an Azure login allowed to create and delete networks, public addresses, network interfaces, VMs and disks in it.
- An image built from this repo, in a form many VMs can be created from, readable by that login. The managed image that `scripts/azure-test.sh` makes is enough. A single uploaded disk is not.
- If DNS is turned on: the right to write records in the zone, which lives in another resource group.
- The repo on GitHub, private, with every commit a machine is built from pushed to a branch there, and a fine-grained token that can only read it (repository contents: read).

For production, later:

- A ready-made managed identity with the same rights, and the right to attach it to the management VM.
- A published image version.

## Overview

Four parts:

1. **The machine**: the Azure resources and cluster for one machine, as OpenTofu.
2. **The management cluster**: one more cluster of the same kind, with Crossplane on it.
3. **The Crossplane layer**: the `TalosMachine` API and the composition that runs part 1 per machine.
4. **Commands and documentation.**

Two things have a demo form and a production form, chosen by settings. Only the demo forms are built and tested here. The module source has one form: the private GitHub repo with a read-only token.

| Thing | Demo | Production, later |
|---|---|---|
| Azure access | The owner's own login, as short-lived tokens served inside the cluster | A ready-made managed identity on the management VM |
| Image | A managed image in the resource group | A gallery image version |

## Part 1: the machine

A new OpenTofu root made to be run by Crossplane. `examples/azure-vm` is not used unchanged: it creates its own resource group, has the wrong names, no DNS and no public ports. Whether the new root, the management root (part 2) and the example share one module is left to the builder; sharing is preferred, because it is what keeps the management cluster "almost identical".

It calls `modules/talos-single-node` as the example does: static public address created first, base config in custom data, full config pushed over the Talos API, bootstrap, kubeconfig, health check.

### One existing resource group

The resource group is a setting. The root reads it and never creates, changes or deletes it. Every machine's resources go into it side by side, and each machine still gets its own virtual network, firewall, address and VM, so machines stay separate from each other.

### Names

Everything derives from the machine name, with the suffixes the old deployment uses. With name `otter`:

| Thing | Value |
|---|---|
| VM and cluster name | `otter` |
| Network, subnet, firewall, address, interface | `otter-vnet`, `otter-snet`, `otter-nsg`, `otter-pip`, `otter-nic` |
| DNS name, when DNS is on | `otter.<zone>` |
| Kubernetes API endpoint | `https://otter.<zone>:6443`, or `https://<public address>:6443` when DNS is off |

Names must not collide with anything already in the group, and with DNS on, with anything already in the zone, which is shared with the old pipeline's deployments. A clash must fail at creation without touching the existing thing, and the failed machine must still delete cleanly.

### DNS

On when a zone is set, off otherwise. Off exists so the demo can run without rights on the shared zone.

The zone lives in its own resource group (`solution.dev.pvarki.fi` in `FDF-PVARKI-SOLUTION-static` for the old deployment; both are settings). Two records per machine:

- An A record `<name>` for the machine's public address.
- A CNAME `*.<name>` pointing at `<name>.<zone>`.

The old deployment creates 34 A records: the name, `mtls.<name>`, sixteen `<service>.<name>` and sixteen `mtls.<service>.<name>`. A DNS wildcard also matches names more than one label deep, so the one CNAME covers all of them, `sandbox.cryptpad.<name>` included, as long as no other record exists below `<name>`. The root must create none.

The A record must exist before the VM is created, as in the old deployment, so that nothing looks the name up before it resolves.

### Firewall

Carried over from `vnet.tf` of the old deployment. `scripts/azure-test.sh` already has the same list.

Open to everyone:

| Rule | Protocol | Ports |
|---|---|---|
| HTTP, HTTPS | TCP | 80, 443 |
| Keycloak | TCP | 9443 |
| TAK | TCP | 8089, 8090-8094, 8443, 9000-9002 |
| Matrix RTC | TCP | 5349, 7881 |
| Matrix RTC | UDP | 3478, 7882 |
| MediaMTX | TCP | 1936, 8322, 8890, 9888, 9889, 9996, 9997 |
| MediaMTX | UDP | 8890 |
| Mumble | TCP | 64738 |

Restricted to the admin networks (a setting), which must include the address the management cluster's traffic comes from:

- Kubernetes API, TCP 6443. The old rule that refuses the whole internet as a source stays.
- Talos API, TCP 50000. New.

Dropped: SSH on 22. Talos has none. The rule allowing traffic inside the subnet stays.

### Tags, size, disk

- Tags on every resource that takes them: `fi.fdf.pilvi.expires`, `backup = nobackup`, and one tag carrying the machine's name, so that everything belonging to a machine can be listed even when the state has lost track of it.
- The expiry defaults to three months after creation (the old `2190h`), or a date given on the machine. **It must be fixed at creation.** The old code derives it from `timestamp()`, which changes on every plan; under Crossplane that would make every plan differ and the provider would re-apply forever.
- Defaults: the resource group's region, `Standard_D4ads_v5`, 128 GB OS disk. These are what the old deployment and `scripts/azure-test.sh` use. No separate data disk: the Talos module keeps volumes on the OS disk.

### Image

A setting: any image id a VM can be created from. The root no longer builds it from a gallery definition and `versions.json`. With a mismatched image the cluster still works; the add-on images are then pulled from the network instead of the cache.

### Outputs

`kubeconfig` and `talosconfig` (sensitive), and the public address, the DNS name if any, and the expiry date (not sensitive).

### Never replaced

The VM resource must be written so that no later plan replaces it: changes to the image id and to custom data are ignored after creation. Together with the pinning in part 3 this is what makes a machine immutable. The builder must check that a second plan, right after a successful apply, is empty. If it is not, the provider re-applies on every poll.

## Part 2: the management cluster

Any single-node cluster made from this repo's image and module will do, because the install command (part 4) works against whatever cluster the kubeconfig points at. Two are supported:

- **The local QEMU test VM** (`nix run .#vm`). It is the same kind of Talos cluster and costs nothing. The demo starts here.
- **An Azure VM** from a second root in this repo, created by hand with OpenTofu in the same resource group. It cannot be created by Crossplane, because it is where Crossplane runs. It differs from a machine in three ways: no public ports (only 6443 and 50000, from the admin networks), no wildcard record, and an optional ready-made identity to attach (see below). Its OpenTofu state is whoever-runs-it's to keep.

Either way, the address its traffic leaves from must be in the machines' admin networks: the workstation's public address for the local VM, the VM's own static address in Azure.

Losing the management cluster loses the state and kubeconfigs of every machine. The owner has accepted that.

### Azure access

The OpenTofu provider pod is configured to authenticate as a managed identity (`ARM_USE_MSI`, with the subscription and tenant ids), in both forms. What differs is who answers its request for a token.

- **Production, later:** Azure's own metadata service on the management VM, for a ready-made identity attached to that VM. Nothing is stored. The management root takes the identity's id as an optional input and creates neither it nor its roles. Not built into the demo and unproven: it needs a pod on Talos with Cilium to reach the metadata service.
- **Demo:** a small stand-in inside the cluster answers instead (`ARM_MSI_ENDPOINT` points at it). It serves a token taken from the owner's own `az login` on the workstation, which a command pushes into a Secret. Such a token lasts about an hour, so the command also keeps it fresh while the demo runs.

Why this route: the Azure provider documents no way to be handed a ready-made access token, and its Azure CLI method needs `az` and a login cache inside the pod. It does document a custom managed-identity endpoint, and the authorizer's source shows the protocol is one GET that reads `access_token` and `expires_in` from JSON. That is read from documentation and source, not tried; it is the first thing to try.

What the stand-in must get right:

- It is installed only for the demo form, never beside a real identity.
- A token that has expired, or is about to, must not be handed out as good. Creating or deleting with a stale token must fail clearly and say to refresh it.
- The token is the owner's full Azure access for its lifetime, and any pod in the cluster can ask for it. Acceptable on a demo cluster the owner controls; the README says so plainly.

### What the install puts on it

Crossplane, provider-opentofu, the composition functions, the provider's settings, the `machines` namespace with its provider configuration, the `TalosMachine` API, and for the demo form the token stand-in. The GitHub token is put in by its own command (part 4).

## Part 3: the Crossplane layer

### Versions

Crossplane 2.5 and provider-opentofu v1.2.0 or later, both pinned in `versions.json` beside the other versions. Earlier provider versions are not acceptable: v1.2.0 fixed the silent stuck apply, a hang when deleting a namespace that holds Workspaces, and a process leak. The composition functions are pinned too.

### The API

```yaml
apiVersion: cluster.opendefence.fi/v1alpha1
kind: TalosMachine
metadata:
  name: otter
  namespace: machines
spec: {}
```

| Field | Default | Meaning |
|---|---|---|
| `metadata.name` | required | The machine name. Lowercase letters, digits and hyphens, starting with a letter, at most 40 characters. |
| `spec.vmSize` | `Standard_D4ads_v5` | Azure VM size. |
| `spec.diskSizeGb` | `128` | OS disk size. |
| `spec.expires` | three months ahead | `yyyy-mm-dd`, for the expiry tag. |
| `spec.release` | the installed commit | The commit id (40 hex characters) the machine is built from. Filled in at creation. Not meant to be set by hand. |

`spec: {}` is required even with no fields: Kubernetes rejects the resource without it (seen in the trial).

`kubectl get talosmachines` shows each machine's state, address or DNS name, expiry and release. Ready means the first apply finished, which includes the bootstrap and the health check.

The Secret is `<name>-kubeconfig` in the same namespace, with keys `kubeconfig` and `talosconfig`. The provider writes every output into it, so the non-sensitive ones are there too.

### One namespace

Machines live in the `machines` namespace. The provider configuration, the OpenTofu state Secrets and the kubeconfig Secrets are all there, and nowhere else. A `TalosMachine` created in another namespace finds no provider configuration and never starts. This keeps names unique, which the shared resource group and DNS need, with no extra machinery.

### How a machine is built

The composition produces one `Workspace` per machine:

- **Source:** the GitHub repo (a setting) at the machine's commit, fetched whole, with `entrypoint` set to the machine root. Never the `//subdir` form.
- **State:** the `kubernetes` backend, in the `machines` namespace. One state Secret and one lock per machine.
- **Azure access:** environment variables on the provider pod, the same for every machine. The root's own `provider "azurerm"` block stays as it is; the provider configuration injects only the backend.
- **Inputs:** the machine's name and spec fields, plus the settings.

### Module source

The private GitHub repo, over HTTPS, with a fine-grained read-only token handed to the provider as a git credentials file (the research note has the recipe). A command stores the token in the cluster; it reads it from a prompt and never prints it.

A machine is pinned to a commit id, not a tag or a branch, because a commit id cannot be moved to other content. Two rules follow, both because a machine's code is fetched again whenever the provider pod restarts, and a delete needs it too:

- **Every commit a living machine was built from must stay fetchable.** It must stay on a branch on GitHub: no force-push or branch deletion that drops it. A machine whose commit is gone cannot be deleted until the commit is pushed again.
- **The install refuses a commit that is not on GitHub yet,** and a working tree with uncommitted changes, so the default for new machines always exists there.

### Pinning

A machine keeps the release it was created with:

- `spec.release` gets its default from the commit the install was run from when the machine is created, and Kubernetes stores it. Installing from a newer commit changes the default for new machines only.
- The machine's own fields cannot be changed after creation. Enforce this per field: Crossplane writes its own bookkeeping under `spec.crossplane`, so a rule over the whole `spec` would break it.
- The root ignores image and custom-data changes (part 1).

An earlier idea, forbidding the provider to ever re-apply, is rejected: an interrupted first apply finishes through a re-apply, as the trial showed.

Changing a setting such as the admin networks re-renders existing machines and may update their firewall rules in place. That is acceptable. No setting may replace a VM; settings that only make sense at creation are documented as such.

### Provider settings

Starting values, to be adjusted from the Azure runs:

- `--max-reconcile-rate` at about the management cluster's CPU count, so machines are created in parallel.
- `--timeout` well above the default 20 minutes. One reconcile covers init, plan, apply and a health wait of up to 10 minutes.
- Plugin cache left on. The cost is that a machine requested while another is still being created waits for that one. Turning it off removes the wait but downloads the providers once per machine. Revisit if the wait hurts.

### Deleting

Deleting the `TalosMachine` deletes the Workspace, which runs the destroy and removes the Secret, state and lock. Because a plain delete returns before the destroy finishes, the delete command (part 4) waits in the foreground and reports a failed destroy.

Deleting must work when the node is stopped, broken or unreachable. The health check in `modules/talos-single-node` is a data source and is read on every plan, with a 10-minute timeout; the research expects it to stall plans and destroys for an unreachable node. The builder must make the destroy not depend on the node answering, and must test it.

### When a machine sticks

If the provider pod restarts during a machine's first apply, the Workspace reports `cannot determine creation result - remove the crossplane.io/external-create-pending annotation if it is safe to proceed` and does nothing more, deletes included. One command (part 4) applies the fix proven in the trial: remove that annotation, then set `crossplane.io/reconcile-requested-at` so the provider retries now.

If the retry then fails because an Azure resource already exists (created, but the restart came before it was recorded), the way out is to delete the machine and create it again under the same or another name. Whatever the destroy did not know about stays behind in the shared resource group. The machine-name tag is how it is found: the delete command lists what still carries the tag, and the README gives the query. How often real Azure operations leave such a gap is unknown and is on the list to observe.

### Known limits, accepted

- `Ready` goes stale. Once a machine was Ready, it keeps saying so when the node later becomes unreachable; only `Synced` turns false.
- Nothing shows while a first apply runs. The Workspace gets its first status when the apply ends.
- The provider's service account can read every Secret in the management cluster. That is how Crossplane grants providers access.
- The OpenTofu state Secret holds each cluster's certificate authority keys, unencrypted beyond what the cluster does for Secrets.
- With the demo form of Azure access, machines can only be created, checked or deleted while a fresh token is being supplied from the workstation.

## Part 4: commands and documentation

Each is a flake app with a task of the same meaning in `Taskfile.yml`, as the repo already does. Names are the builder's.

| Command | Does |
|---|---|
| Install | Installs or updates everything in part 2 on the cluster the kubeconfig points at. |
| GitHub token | Stores a read-only GitHub token for the repo in the cluster. Reads it from a prompt and never prints it. |
| Azure token | Pushes a token from the workstation's `az login` into the cluster and keeps it fresh until stopped. Demo form only. Never takes or prints the token. |
| Kubeconfig | Writes a machine's kubeconfig (and talosconfig) to files or prints the exports. |
| Delete | Deletes a machine in the foreground and waits; says so if the destroy failed, and lists anything still tagged with the machine's name. |
| Unstick | Applies the fix for a stuck first apply, after checking the Workspace shows exactly that error. |

Creating a machine is `kubectl apply` of the six lines above, and listing is `kubectl get talosmachines`; neither gets a command. A plain `kubectl delete` keeps working too.

**Settings** live in one Nix file: subscription and tenant ids, resource group, DNS zone and its resource group (or none), image id, admin networks, the GitHub repo's address, and which form of Azure access is in use. Nothing secret.

**README**: a new section for the management cluster and the machine API, written like the existing ones; the preconditions with the exact permissions to request; and a checklist of what has not yet run in Azure, in the style of section 11.

## How we will know it works

**First, three short Azure trials, before anything else is built.** Each can overturn part of this design. They need the owner's Azure login and create real resources in the owner's resource group, so each is run together with the owner.

1. From a pod in a local cluster, an OpenTofu run with the Azure provider reads the resource group using a token served by a stand-in endpoint. This proves the demo form of Azure access.
2. The machine root, run by hand with `tofu` from the workstation, turns into a healthy cluster inside the existing resource group, and a second plan is empty.
3. With that machine's VM stopped, a destroy completes and leaves nothing tagged with its name.

Offline, in `nix flake check` and `nix run .#test-tf`:

- The new roots and any new module pass `fmt`, `validate` and module tests under both `terraform` and `tofu`, with committed lock files for both registries.
- Module tests with overridden resources cover: every name derived from the machine name; no resource group created; with DNS on, exactly one A record and one wildcard CNAME, and with DNS off, none; every public rule from the table; 6443 and 50000 limited to the admin networks; no rule for port 22; the machine-name tag on every resource; the expiry tag unchanged between two plans.
- The rendered Crossplane manifests are valid against their schemas, and the composition renders a Workspace with the expected source, entrypoint and inputs for a sample machine.

Locally, with the QEMU test VM as the management cluster:

- The install command brings up Crossplane, the provider, the API and the token stand-in.
- With a stub module that creates no cloud resources, a `TalosMachine` goes Ready, its Secret appears, and deleting it removes everything.
- Killing the provider pod during a stub apply produces the stuck state, and the unstick command clears it.
- After the provider pod restarts, which empties its copies of the code, an existing stub machine can still be deleted.

The demo itself, in Azure, with the owner, and as a README checklist:

- A machine goes from `kubectl apply` to Ready; record how long it takes.
- The kubeconfig from the Secret works against the machine's API endpoint.
- With DNS on: `<name>`, `tak.<name>`, `mtls.tak.<name>` and `sandbox.cryptpad.<name>` all resolve to the machine's address.
- A public port answers from anywhere; 6443 and 50000 do not answer from outside the admin networks.
- The Workspace does not apply again at the next poll.
- Two machines created together are both Ready, in about the time of one.
- Installing from a newer commit leaves an existing machine untouched.
- Deleting a machine leaves nothing tagged with its name, and nothing else in the resource group changed.
- A machine whose VM was stopped in the portal can still be deleted.

## Left to the builder

- Directory layout and names of the new roots, module, manifests and commands.
- Whether the machine root, the management root and the example share a module.
- Which composition functions to use, and how the manifests are rendered and pinned in Nix.
- How settings reach the composition.
- What the token stand-in is made of, and how the Azure token is kept fresh.
- The exact provider flags and poll interval.
- How the destroy is made independent of the node answering.
- How the composition and install are tested offline.
- The OpenTofu state backend of the Azure management root.

## Things to verify during the build

1. The Azure provider, as pinned in this repo, accepts a custom managed-identity endpoint and works with a user's token served from it (trial 1).
2. A second plan of the machine root is empty (trial 2).
3. The destroy of an unreachable machine completes, and how long a plan for one blocks a worker (trial 3).
4. `Standard_D4ads_v5` offers nested virtualization, which the image's Kata runtime needs. The README names `Standard_D4s_v5` as a size that does.
5. The state of one machine fits a Kubernetes Secret (1 MiB after compression). The research estimates it does, with room.
6. A wildcard CNAME beside the A record behaves as described in Azure DNS, deeper names included. Only if the owner's login can write to the zone.
7. Per-field immutability and the `spec.release` default behave as described under Crossplane 2.5.
8. What a provider restart during a real Azure apply leaves behind.
9. The node works with its API endpoint given as a DNS name. It should: Cilium and the kubelet reach the API through Talos's local proxy, not the public name.
10. The provider pod has enough disk for the OpenTofu providers, and how much memory a first apply takes.

## Designer's calls

For the owner to check while reading.

1. **Crossplane runs the existing OpenTofu** through provider-opentofu, one Workspace per machine. Played back and not objected to.
2. **A new root for machines**, not `examples/azure-vm` unchanged, and it never creates a resource group.
3. **Your own login reaches the provider pod as short-lived tokens through a stand-in for Azure's metadata service.** This is my answer to "my own creds maybe?". It is the only route I found that needs no service principal and no `az` inside the pod, and it uses the same provider configuration a real identity will. Unproven until trial 1.
4. **Each machine is pinned to a commit id**, not a tag, because a tag can be moved. (The GitHub source itself was the owner's decision.)
5. **The image is an image id setting**, so the managed image your test script makes can be used. The root stops deriving it from the gallery and `versions.json`.
6. **DNS is optional**, on when a zone is set. Off is there in case your login cannot write to the shared zone.
7. **The local QEMU VM is a supported management cluster**, and the demo starts there. The Azure management root is built too.
8. **Three Azure trials come first, run with you**, in your resource group and at your cost.
9. **A machine-name tag on every resource** replaces "delete the resource group" as the way to find leftovers.
10. **The Kubernetes API endpoint is the DNS name** when DNS is on.
11. **One namespace, `machines`,** holds every machine and every secret.
12. **API name:** `TalosMachine` in group `cluster.opendefence.fi`. The group was chosen by the owner at approval.
13. **Pinning by stored release and immutable fields**, not by forbidding re-apply.
14. **The Secret holds the talosconfig as well as the kubeconfig.**
15. **No commands for create and list.** `kubectl` does both.
16. **`spec.location` is gone.** Machines take the resource group's region.
