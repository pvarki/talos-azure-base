# Crossplane v2 + provider-opentofu for one-VM Talos clusters

Research date: 2026-12-14. Sections 1 to 5 come from reading source and docs; nothing in them was run. Section 6 records a hands-on trial on a throwaway local cluster the same day. It confirms most of section 2 and corrects two points: what a killed apply leaves behind on v1.2.0, and whether a long shutdown allowance prevents it.

**How to read the labels**

- **[V]** verified: I read it in a primary source (source code at a release tag, the project's own docs, its issue tracker, or a registry response) and the link points there.
- **[I]** inferred: it follows from verified facts but was not tested.

**Versions examined**

| Thing | Version | Date |
|---|---|---|
| provider-opentofu | v1.2.0 (the files cited are byte-identical on `main` at `5607a5e`) | 2026-11-27 |
| Crossplane | v2.5.0, docs `v2.5` | 2026-11-24 |
| crossplane-runtime (used by the provider) | v2.5.0 | |
| OpenTofu (bundled in the provider image) | v1.13.10 | 2026-11-23 |
| hashicorp/go-getter (used by the provider) | v1.8.10 | 2026-10-06 |
| siderolabs/terraform-provider-talos | v0.12.0 | 2026-09-21 |
| hashicorp/azurerm | v5.16.0 (this repo pins `~> 5.16`) | 2026-12-03 |

## 1. Verdict

The proposal holds up: a namespaced composite resource that composes one namespaced `Workspace` (`opentofu.m.upbound.io/v1beta1`) can run `examples/azure-vm` from a git tag, put the kubeconfig in a Secret in the XR's namespace, and destroy the VM when the XR is deleted, and nothing found blocks that. It does not work with the provider's defaults, though: it needs `source: Remote` with `entrypoint` (not `//subdir`), an explicit state backend, Azure credentials through environment variables, and non-default provider flags. The real cost is operational: the provider runs `tofu apply -auto-approve` on any plan diff (so a tag bump replaces VMs unattended), a provider pod restart during the first apply leaves the Workspace stuck until a person intervenes, and this module's health-check data source can hold the provider's only worker for ten minutes at a time. Wrapping OpenTofu is still the sensible route, but not because no Crossplane provider for Talos exists: two exist, and neither fits.

## 2. What would bite us

### Corrections to the starting assumptions

1. **Namespaced resources arrived in v1.0.0, not v1.1.2.** [V] The v1.0.0 notes (2025-09-18) say: "New namespace-scoped MR APIs are available under the **`opentofu.m.upbound.io`** API group." v1.1.2 (2026-04-17) is a dependency and CVE release only. Sources: [v1.0.0](https://github.com/upbound/provider-opentofu/releases/tag/v1.0.0), [v1.1.2](https://github.com/upbound/provider-opentofu/releases/tag/v1.1.2).
2. **A Crossplane provider for Talos does exist. Two do.** [V] [`crossplane-contrib/provider-talos`](https://github.com/crossplane-contrib/provider-talos) and [`inc4-ops/provider-talos`](https://github.com/inc4-ops/provider-talos). Neither is a fit; see question 12.
3. **`upbound/provider-terraform` is gone.** [V] `https://github.com/upbound/provider-terraform` returns 404. The project lives at [`crossplane-contrib/provider-terraform`](https://github.com/crossplane-contrib/provider-terraform). Issue links into the old repository are dead, and the issue numbers there do not match the new repository.
4. **Hunches that were right.** [V] go-getter copies only the subdirectory (and wipes the destination first). `--max-reconcile-rate` defaults to 1. Crossplane v2 removed connection secrets for XRs.
5. **This repo is on azurerm 5.x, not 4.x.** [V] `examples/azure-vm/versions.tf` pins `~> 5.16`. The 4.0 rule (explicit subscription id) still applies, and 5.0 added one more change; see question 5.

### Findings that change the design, most serious first

**1. Every plan diff is applied without review, and a module tag bump replaces the VM.**
- [V] On each reconcile the provider runs `tofu plan -detailed-exitcode`; exit code 2 leads to `tofu apply -no-color -auto-approve -input=false`. Sources: [`opentofu.go` L531-L576, L578-L621](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/opentofu/opentofu.go#L531-L621), [`workspace.go` L414-L522](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L414-L522).
- [V] In this repo the VM image is `"${var.gallery_image_definition_id}/versions/${module.talos.image_version}"` and `image_version` comes from `versions.json` at the checked-out ref. azurerm says of `source_image_id`: "Changing this forces a new resource to be created." Source: [azurerm `linux_virtual_machine`](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/website/docs/r/linux_virtual_machine.html.markdown).
- [V] XRs default to the `Automatic` composition update policy: "Automatically use the latest `CompositionRevision`." Source: [Composition revisions](https://docs.crossplane.io/v2.5/composition/composition-revisions/).
- [I] So editing the git tag in the Composition re-plans every existing machine, and any machine whose image version changed is destroyed and recreated on its next reconcile, with its data. The "optional image version" input in the proposal is really "which git ref", because the image version is tied to the ref.
- Options: carry the ref as an XR field set at creation; set `spec.crossplane.compositionUpdatePolicy: Manual` on XRs; or give the Workspace `managementPolicies` without `Update` so a machine is never re-applied after creation ([management policies table](https://docs.crossplane.io/v2.5/managed-resources/managed-resources/#managementpolicies)).

**2. A provider pod restart during the first apply leaves the Workspace stuck.**
- [V] Before calling `Create`, the managed reconciler writes the `crossplane.io/external-create-pending` annotation. If the process dies before it records success or failure, the next reconcile refuses to continue: "cannot determine creation result - remove the crossplane.io/external-create-pending annotation if it is safe to proceed", and does not requeue. The only escape is `WithDeterministicExternalName(true)`. Sources: [`reconciler.go` L1197-L1207, L1487, L1502-L1541](https://github.com/crossplane/crossplane-runtime/blob/v2.5.0/pkg/reconciler/managed/reconciler.go#L1197-L1207), [`meta.go` L363-L379](https://github.com/crossplane/crossplane-runtime/blob/v2.5.0/pkg/meta/meta.go#L363-L379).
- [V] provider-opentofu does not set that option. Source: [`workspace.go` L127-L135](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L127-L135).
- [V] The state lock is a Kubernetes `Lease` with no expiry; a killed `tofu` leaves it held. Source: [kubernetes backend `client.go` L153-L212](https://github.com/opentofu/opentofu/blob/v1.13.10/internal/backend/remote-state/kubernetes/client.go#L153-L212). The provider README lists it as a known limitation: "The workspace lock will also likely be left in place and need to be manually removed before the Workspace can be reconciled again." Source: [README, Known limitations](https://github.com/upbound/provider-opentofu/blob/v1.2.0/README.md#known-limitations).
- [V] v1.2.0 softened this: on context cancel `tofu` now gets SIGTERM rather than SIGKILL, and there is a `--graceful-shutdown-timeout` flag (default 30s). Sources: [`opentofu.go` L668-L682](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/opentofu/opentofu.go#L668-L682), [`main.go` L71](https://github.com/upbound/provider-opentofu/blob/v1.2.0/cmd/provider/main.go#L71). OpenTofu treats SIGTERM as a graceful interrupt: [`signal_unix.go`](https://github.com/opentofu/opentofu/blob/v1.13.10/cmd/tofu/signal_unix.go), [`commands.go` L475-L489](https://github.com/opentofu/opentofu/blob/v1.13.10/cmd/tofu/commands.go#L475-L489).
- [I] The first apply here takes minutes (VM, boot, bootstrap, health wait), so the exposure window is large. A node drain, an OOM kill or a provider upgrade in that window means: delete or clear the `lock-tfstate-…` Lease, then remove the annotation, by hand. The 30s defaults (graceful shutdown and the pod's termination grace period) are too short for an Azure VM create to finish cleanly.

**3. Throughput: one worker by default, a global lock when you raise it, and a health check that can hold the worker for ten minutes.**
- [V] `--max-reconcile-rate` defaults to 1. `--timeout` defaults to 20m and covers all external calls of one reconcile together (init, plan, apply). Sources: [`main.go` L64-L75](https://github.com/upbound/provider-opentofu/blob/v1.2.0/cmd/provider/main.go#L64-L75), [`reconciler.go` L726-L730, L1007-L1011](https://github.com/crossplane/crossplane-runtime/blob/v2.5.0/pkg/reconciler/managed/reconciler.go#L1007-L1011).
- [V] With the plugin cache on (the default), `tofu init` takes a process-wide write lock and `apply`, `destroy`, `output` and `state list` take read locks. Source: [`opentofu.go` L166-L171, L191-L194, L598-L601](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/opentofu/opentofu.go#L166-L194). Go's `RWMutex` blocks new readers once a writer is waiting ([sync.RWMutex](https://pkg.go.dev/sync#RWMutex)). [I] So a new machine's `init` waits for every running apply to finish, and while it waits no other apply or destroy can start. Open issue [#120](https://github.com/upbound/provider-opentofu/issues/120) reports exactly this and has no maintainer reply.
- [V] `data.talos_cluster_health` has a default read timeout of 10 minutes and is read "during any refresh or planning operation". Sources: [`talos_cluster_health_data_source.go` L224](https://github.com/siderolabs/terraform-provider-talos/blob/v0.12.0/pkg/talos/talos_cluster_health_data_source.go#L224), [data source docs](https://github.com/siderolabs/terraform-provider-talos/blob/v0.12.0/docs/data-sources/cluster_health.md).
- [V] A failed reconcile is retried with per-item backoff from 1s up to 60s, not at the poll interval. Source: [`ratelimiter/default.go` L42-L44](https://github.com/crossplane/crossplane-runtime/blob/v2.5.0/pkg/ratelimiter/default.go#L42-L44).
- [I] Put together: one unreachable node makes each plan block for 10 minutes and fail, then retry within a minute. With one worker that starves every other machine. It also blocks deleting a broken machine, because `tofu destroy` refreshes first ("A destroy plan starts by running Refresh to read any pending data sources", [`context_plan.go` L434-L449](https://github.com/opentofu/opentofu/blob/v1.13.10/internal/tofu/context_plan.go#L434-L449)).
- Design consequence: `examples/azure-vm` does not expose `wait_for_health`. A root module made for Crossplane should, or should set a short `timeouts.read`, and the Workspace should probably carry `destroyArgs: ["-refresh=false"]`.

**4. `//subdir` in the module string breaks this repo's relative paths. Use `entrypoint`.**
- [V] The provider fetches `Remote` modules with go-getter directly into the workspace directory. With a `//subdir`, go-getter downloads to a temp directory, then removes the destination and copies only the subdirectory. Sources: [`workspace.go` L273-L285](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L273-L285), [go-getter `client.go` L128-L153, L329-L345](https://github.com/hashicorp/go-getter/blob/v1.8.10/client.go#L128-L153).
- [V] `entrypoint` exists for this case: "the whole repository will be checked out but terraform will be initialized in the `relative-path-iam` subdirectory". Source: [Configuration.md, Custom Entrypoint](https://github.com/upbound/provider-opentofu/blob/v1.2.0/docs/monolith/Configuration.md#custom-entrypoint-for-terraform-invocation).

**5. There is no usable default state backend.**
- [V] "`provider-opentofu` does not persist state". Without a `backend` block a new Workspace never syncs: `tofu state list` fails with "No state file was found". Sources: [README](https://github.com/upbound/provider-opentofu/blob/v1.2.0/README.md#known-limitations), [issue #135](https://github.com/upbound/provider-opentofu/issues/135).

**6. Secrets land where tenants can read them.**
- [V] "All outputs are written to the connection secret", and for a namespaced Workspace that Secret can only be in the Workspace's own namespace (the reference has a `name` and nothing else). `examples/azure-vm` outputs `talosconfig` as well as `kubeconfig`. Sources: [README](https://github.com/upbound/provider-opentofu/blob/v1.2.0/README.md), [CRD L276-L288](https://github.com/upbound/provider-opentofu/blob/v1.2.0/package/crds/opentofu.m.upbound.io_workspaces.yaml#L276-L288).
- [I] Anyone who can read Secrets in the XR's namespace gets the Talos `os:admin` client config, whatever the composed "kubeconfig only" Secret contains. A Crossplane-specific root module should not output `talosconfig`.
- [I] The state Secret will hold everything the module's resources hold: machine secrets, kubeconfig, the unused TLS key. It is gzip-compressed and otherwise unprotected, in the backend's namespace.
- [V] Crossplane grants every provider's service account edit rights on Secrets, ConfigMaps, Events and Leases cluster-wide. Source: [`roles.go` L75-L81](https://github.com/crossplane/crossplane/blob/v2.5.0/internal/controller/rbac/provider/roles/roles.go#L75-L81). That is why the kubernetes backend works with `in_cluster_config` and no extra RBAC, and it also means the provider can read every Secret in the management cluster.

**7. Azure credentials must come through the environment, and the provider's own Azure example does not fit.**
- [V] ProviderConfig credentials are written as files into the working directory; they are not turned into environment variables. Source: [`workspace.go` L304-L313](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L304-L313).
- [V] The provider's Azure example injects a second `provider "azurerm"` block through `spec.configuration`. This repo's root already declares one, so that pattern would be a duplicate provider configuration. Source: [`providerconfig-azure.yaml`](https://github.com/upbound/provider-opentofu/blob/v1.2.0/examples/cluster/providerconfig-azure.yaml).
- [V] In a namespaced Workspace, `env[].secretKeyRef` has only `name` and `key`; the Secret is read from the Workspace's namespace. Source: [`workspace.go` L332-L363](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L332-L363).
- [I] That leaves two realistic choices: one identity for all machines, set on the provider pod (workload identity or a service principal in a `DeploymentRuntimeConfig`), or a credentials Secret copied into every tenant namespace.

**8. The provider pod must reach every VM, from an address the NSG allows.**
- [V] "The provider does not talk to OpenTofu over an API; it runs the `tofu` binary that is baked into the controller image". Source: [Configuration.md](https://github.com/upbound/provider-opentofu/blob/v1.2.0/docs/monolith/Configuration.md#bundled-opentofu-version).
- [I] So the Talos API (50000) and Kubernetes API (6443) calls come from the provider pod. `admin_cidr` has to be the management cluster's egress address, which must be stable, and the management cluster's egress policy must allow those ports to arbitrary Azure addresses.

**9. Deleting the XR returns at once; the destroy happens afterwards and can fail out of sight.**
- [V] Default XR deletion is `Background`: "Crossplane stops managing the parent composite resource as soon as you delete it. Kubernetes deletes its child composed resources after it removes the parent composite resource." `Foreground` is alpha behind `--enable-function-controlled-deletion`. Source: [Compositions, deletion policy](https://docs.crossplane.io/v2.5/composition/compositions/).
- [I] A failed `tofu destroy` shows only on the orphaned Workspace, which keeps its finalizer and retries forever.
- [V] Nothing in the provider reconciles `ClusterProviderConfig`, so it gets no in-use finalizer. Sources: [`namespaced/opentofu.go` L20-L45](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/opentofu.go#L20-L45), [`config.go` L25-L44](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/config/config.go#L25-L44). [I] Deleting it while machines exist is not blocked, and afterwards their reconciles and deletes fail at "cannot get provider config".

**10. `Ready=True` goes stale.**
- [V] The Workspace sets `Ready=True` when a plan shows no diff or an apply succeeds. When a later plan fails, the reconciler only sets `Synced=False`; it does not touch `Ready`. Sources: [`workspace.go` L459-L464, L520](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L459-L464), [`reconciler.go` L1289-L1307](https://github.com/crossplane/crossplane-runtime/blob/v2.5.0/pkg/reconciler/managed/reconciler.go#L1289-L1307).
- [I] An XR whose node has gone unreachable still reports Ready.

**11. Packaging and upkeep are Upbound's, on Upbound's terms.**
- [V] The package is only at `xpkg.upbound.io/upbound/provider-opentofu`. No community-hosted build exists (`crossplane-contrib/provider-opentofu` is 404 on GitHub and absent from `xpkg.crossplane.io`).
- Upbound's policy, read through an automated page reader (wording may not be exact): users without a subscription can pull main releases "published within the last 12 months"; backport releases need a paid subscription; effective 14 October 2025. Source: [Package policies](https://docs.upbound.io/manuals/packages/policies/).
- [V] On 2026-12-14 an anonymous token could pull every tag from v0.1.0 (2024-09-27) to v1.2.0, manifests and layers. So the 12-month window is not enforced for this package today. Treat the policy as the contract and mirror the version you pin.
- [V] The provider's docs are partly stale: they configure flags with `ControllerConfig`, a type Crossplane v2 removed, and describe a `--enable-external-secret-stores` flag the binary no longer has. Sources: [Configuration.md](https://github.com/upbound/provider-opentofu/blob/v1.2.0/docs/monolith/Configuration.md), [What's new in v2](https://docs.crossplane.io/v2.5/whats-new/). The provider's composition examples use the removed `spec.resources` style and claims ([example](https://github.com/upbound/provider-opentofu/blob/v1.2.0/examples/cluster/transition/01-composition-tf-only/composition.yaml)).

## 3. Findings by question

### 1. Project health and packaging

- **Latest version**: v1.2.0, 2026-11-27. [V] [Releases](https://github.com/upbound/provider-opentofu/releases).
- **Cadence**: 27 releases since v0.1.0 (2024-09-27). In 2026 roughly one every three to four weeks, nearly all dependency and CVE bumps. Feature releases: v1.0.0 (2025-09-18), v1.1.0 (2026-02-24), v1.2.0 (2026-11-27). [V] same page.
- **Bundled OpenTofu**: v1.13.10 in v1.2.0 ([Dockerfile L6](https://github.com/upbound/provider-opentofu/blob/v1.2.0/cluster/images/provider-opentofu/Dockerfile#L6)); upstream's latest is v1.13.11 (2026-11-30). It cannot be changed at runtime. [V] History is less good: all of v1.1.0 to v1.1.11 shipped 1.10.0 while the notes said 1.10.8 ([#130](https://github.com/upbound/provider-opentofu/issues/130), [v1.1.12 notes](https://github.com/upbound/provider-opentofu/releases/tag/v1.1.12)), and OpenTofu 1.11 support was asked for in February 2026 ([#122](https://github.com/upbound/provider-opentofu/issues/122)) and delivered in late November. This repo needs `>= 1.7`, so it is satisfied.
- **Licence**: Apache-2.0. [V] [LICENSE](https://github.com/upbound/provider-opentofu/blob/v1.2.0/LICENSE).
- **Maintainers**: five Upbound employees in [OWNERS.md](https://github.com/upbound/provider-opentofu/blob/v1.2.0/OWNERS.md); package metadata says "developed and supported by Upbound" ([crossplane.yaml](https://github.com/upbound/provider-opentofu/blob/v1.2.0/package/crossplane.yaml)). [V] Recent commits come from Upbound staff, Renovate and a few outside contributors. 65 stars, 8 open issues, 2 open PRs. Thirteen issues were closed on one day (2026-11-16), which reads as a triage sweep after a quiet period.
- **Relation to provider-terraform**: a renamed copy that has since diverged. [V] The provider-terraform README says it "is frozen at Terraform 1.5.7 ... For newer capabilities, consider provider-opentofu instead" ([README](https://github.com/crossplane-contrib/provider-terraform/blob/main/README.md)). The code carries the same author notes and even a comment linking to `issues/239`, mechanically rewritten to a provider-opentofu URL that never existed ([opentofu.go L553-L555](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/opentofu/opentofu.go#L553-L555)). The `--poll`, `--timeout` and `--max-reconcile-rate` defaults match ([provider-terraform `main.go`](https://github.com/crossplane-contrib/provider-terraform/blob/main/cmd/provider/main.go)). provider-terraform issues therefore usually apply. The issues filed while it lived under `upbound/` are not reachable: the old URLs are 404 and the numbers in the new repository point at different items (the old #239 is now an unrelated dependency PR). provider-terraform itself is not an option here: this repo requires `>= 1.7`.
- **Hosting**: `xpkg.upbound.io/upbound/provider-opentofu`, linux/amd64 and linux/arm64, about 75 MB compressed. [V] registry probe, 2026-12-14.
- **Access**: anonymous pull works today for all tags (see finding 11). The Marketplace page labels it "Upbound Official" and lists compatibility as Crossplane 2.0+ (read through an automated page reader). Source: [Marketplace](https://marketplace.upbound.io/providers/upbound/provider-opentofu).
- **Community-hosted equivalent**: none for OpenTofu. [V] The policy page says OSS-compatible packages in the `upbound` GitHub organisation "are being migrated to crossplane-contrib in due time"; [issue #117](https://github.com/upbound/provider-opentofu/issues/117) asks whether that applies here and has had no answer since 2025-12-23.

### 2. Crossplane v2 fit

- **Current Crossplane**: v2.5.0, 2026-11-24. v2.4 and v2.3 still get patches. [V] [Releases](https://github.com/crossplane/crossplane/releases).
- **Kind**: `apiVersion: opentofu.m.upbound.io/v1beta1`, `kind: Workspace`, scope `Namespaced`. [V] [CRD](https://github.com/upbound/provider-opentofu/blob/v1.2.0/package/crds/opentofu.m.upbound.io_workspaces.yaml), [types](https://github.com/upbound/provider-opentofu/blob/v1.2.0/apis/namespaced/v1beta1/workspace_types.go#L106-L164).

Full `spec` of the namespaced Workspace [V]:

| Field | Type | Notes |
|---|---|---|
| `forProvider.source` | `Remote` \| `Inline` | required |
| `forProvider.module` | string | required. Remote: a go-getter address. Inline: the content of `main.tf` |
| `forProvider.inlineFormat` | `HCL` \| `JSON` | Inline only |
| `forProvider.entrypoint` | string, default `""` | subdirectory to run `tofu` in; rejected if it resolves outside the workspace directory |
| `forProvider.remotePullPolicy` | `Always` (default) \| `IfNotPresent` | |
| `forProvider.vars[]` | `{key, value}`, both strings | passed as `-var` |
| `forProvider.varmap` | free-form object | written as a JSON tfvars file; keeps types |
| `forProvider.varFiles[]` | `{source: ConfigMapKey\|SecretKey, format: HCL\|JSON, configMapKeyRef\|secretKeyRef: {name, key}}` | same namespace only |
| `forProvider.env[]` | `{name, value}` or `{name, configMapKeyRef\|secretKeyRef: {name, key}}` | same namespace only |
| `forProvider.initArgs`, `planArgs`, `applyArgs`, `destroyArgs` | string lists | appended to the built-in arguments |
| `forProvider.enableTofuCLILogging` | bool | |
| `providerConfigRef` | `{kind, name}`, default `{kind: ClusterProviderConfig, name: default}` | kind is `ProviderConfig` or `ClusterProviderConfig` |
| `writeConnectionSecretToRef` | `{name}` | no namespace field |
| `managementPolicies` | list, default `["*"]` | no `deletionPolicy` field in the namespaced kind |

- `status.atProvider` has `outputs`, `checksum` and `remoteSource`.
- **ProviderConfig kinds**: `ProviderConfig` (namespaced; serves Workspaces in its own namespace, and its `secretRef` namespace is overwritten with the Workspace's namespace) and `ClusterProviderConfig` (cluster-scoped; `secretRef` carries its own namespace). Both have the same spec: `credentials[]` (`filename`, `source: None|Secret|Environment|Filesystem`, `secretRef`/`env`/`fs`), `configuration` (inline HCL), `backendFile`, `pluginCache` (default true). [V] [types.go L15-L52](https://github.com/upbound/provider-opentofu/blob/v1.2.0/apis/namespaced/v1beta1/types.go#L15-L52), [client.go L67-L114, L138-L148](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/clients/client.go#L67-L148).
- **Minimum Crossplane**: v2.0 for the namespaced kinds. [V] v1.0.0 notes: "Namespace-scope MR Support (Crossplane v2-only)" and "namespace-scoped CRDs cannot be composed in `v1.x`". The package declares no version constraint.
- **Safe start**: the package declares the `SafeStart` capability. Crossplane's Helm chart activates all managed resources by default; if default activations were turned off, `workspaces.opentofu.m.upbound.io` needs an activation policy. [V] [Activation policies](https://docs.crossplane.io/v2.5/managed-resources/managed-resource-activation-policies/).
- **Legacy kind**: the cluster-scoped `opentofu.upbound.io/v1beta1` Workspace is still served. A namespaced XR cannot use it: "`Namespaced` ... can only compose resources in the same namespace." [V] [XRD scope](https://docs.crossplane.io/v2.5/composition/composite-resource-definitions/#xrd-scope).
- Small trap [I]: the API comment says explicit `vars` take precedence over var files, but the provider passes `-var` arguments before `-var-file` arguments and OpenTofu lets the last one win. Use `varmap` only and the question does not arise. Sources: [`workspace.go` L544-L587](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L544-L587), [variable precedence](https://opentofu.org/docs/language/values/variables/#variable-definition-precedence).

### 3. Module sourcing from a monorepo with relative paths

Three patterns:

| Pattern | Rest of repo on disk? | Verdict |
|---|---|---|
| `source: Remote`, `module: git::https://host/org/repo.git//examples/azure-vm?ref=v1` | No. Only the subdirectory is copied, and the destination is wiped on every pull | Breaks `../../modules/talos-single-node` and `../../versions.json` |
| `source: Remote`, `module: git::https://host/org/repo.git?ref=v1`, `entrypoint: examples/azure-vm` | Yes. Whole repo is in `/tofu/<workspace-uid>/`, `tofu` runs in the subdirectory | **Use this** |
| `source: Inline` with `module "m" { source = "git::https://host/org/repo.git//examples/azure-vm?ref=v1" }` | Yes, under `.terraform/modules/m/` | Works, more boilerplate |

- **How Remote is fetched** [V]: the provider calls go-getter itself (`getter.Client{Src: module, Dst: dir, Mode: ClientModeDir}`), not `tofu init -from-module`, despite what the field description says. Source: [`workspace.go` L273-L285](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L273-L285).
- **Subdirectory behaviour** [V]: "If there is a subdir component, then we download the root separately and then copy over the proper subdir", followed by `os.RemoveAll(realDst)` and `copyDir`. Source: [go-getter `client.go` L128-L153, L329-L345](https://github.com/hashicorp/go-getter/blob/v1.8.10/client.go#L128-L153).
- **Entrypoint** [V]: the working directory becomes `<dir>/<entrypoint>`; credentials files, the injected `crossplane-provider-config.tf` and `.terraform/` all go there. Sources: [`workspace.go` L229-L234, L302-L325, L631-L644](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L229-L234), [namespaced example](https://github.com/upbound/provider-opentofu/blob/v1.2.0/examples/namespaced/workspace-remote-pull-policy-entrypoint.yaml).
- **Pull frequency** [V]: `Always` fetches on every reconcile. Because the directory already exists, go-getter takes its update path each time (delete `.git`, `git init`, fetch, `reset --hard`, checkout, `pull --ff-only`). `IfNotPresent` fetches only when `.terraform.lock.hcl` is missing in the entrypoint directory or the module string changed. Sources: [go-getter `get_git.go` L122-L131, L261-L324](https://github.com/hashicorp/go-getter/blob/v1.8.10/get_git.go#L261-L324), [RemoteModulePullPolicy.md](https://github.com/upbound/provider-opentofu/blob/v1.2.0/docs/monolith/RemoteModulePullPolicy.md). With a pinned tag, use `IfNotPresent`.
- **Inline pattern** [V]: OpenTofu's docs: "OpenTofu will still extract the entire package to local disk, but will read the module from the subdirectory. As a result, it is safe for a module in a sub-directory of a package to use a local path to another module as long as it is in the _same_ package." Source: [Modules in package sub-directories](https://opentofu.org/docs/language/modules/sources/#modules-in-package-sub-directories). The inline root must re-export the outputs and carry the backend block, and `examples/azure-vm` would then be a child module that contains its own `provider` block.
- **Which is right here**: Remote plus `entrypoint`. `examples/azure-vm` is already a root module, so nothing has to wrap it. [I] The ProviderConfig's `configuration` must then hold only the backend block, not another `provider "azurerm"` or `required_providers`.
- **Private repository, Remote** [V]: put a git credential-store file in a Secret and reference it with `filename: .git-credentials` ("use exactly this filename"). The image's `.gitconfig` is `helper = store --file=$GIT_CRED_DIR/.git-credentials`. Sources: [Configuration.md, Private Git repository support](https://github.com/upbound/provider-opentofu/blob/v1.2.0/docs/monolith/Configuration.md#private-git-repository-support), [`workspace.go` L202-L227](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L202-L227).
- **Private repository, Inline** [V]: same mechanism. The source comment reads "Make git credentials available to inline and remote sources", and OpenTofu's installer "will respect any local Git configuration set on your system, including credentials" ([Generic Git repository](https://opentofu.org/docs/language/modules/sources/#generic-git-repository)).
- **Limits on private access**: `GIT_CRED_DIR` is set on the whole provider process, so tokens leak between ProviderConfigs ([#202](https://github.com/upbound/provider-opentofu/issues/202), open; fix in PR #203, unmerged). GitHub App credentials are not supported ([#66](https://github.com/upbound/provider-opentofu/issues/66), open). [I] SSH URLs will not work in the stock image: it installs `git` but no SSH client ([Dockerfile L2](https://github.com/upbound/provider-opentofu/blob/v1.2.0/cluster/images/provider-opentofu/Dockerfile#L2)).
- **Lock file** [V]: this repo commits `examples/azure-vm/.terraform.lock.hcl` with entries for both `registry.terraform.io` and `registry.opentofu.org`, so `tofu init` in the pod is pinned to the same provider versions.

### 4. State

- **Default**: none that works. Without a backend block OpenTofu uses the local backend inside the pod, which is lost on restart and fails on a fresh Workspace ([#135](https://github.com/upbound/provider-opentofu/issues/135)). [V]
- **What the project uses**: the `kubernetes` backend, declared in the ProviderConfig's `configuration`, which is written into every workspace as `crossplane-provider-config.tf`. `backendFile` is an optional partial configuration passed as `-backend-config`; it still needs a `backend "kubernetes" {}` block in HCL. [V] [namespaced example](https://github.com/upbound/provider-opentofu/blob/v1.2.0/examples/namespaced/clusterproviderconfig.yaml), [backend-file example](https://github.com/upbound/provider-opentofu/blob/v1.2.0/examples/cluster/providerconfig-backend-file.yaml).
- **Where state lives** [V]: Secret `tfstate-{workspace}-{secret_suffix}` in the backend's `namespace`. The OpenTofu workspace name is the Workspace's `crossplane.io/external-name`, which defaults to `metadata.name`. Sources: [kubernetes backend docs](https://opentofu.org/docs/language/settings/backends/kubernetes/), [`workspace.go` L386](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L386).
- **Separation between machines** [I]: all Workspaces that share a ClusterProviderConfig store state in one namespace, told apart only by name. Composed resources get generated names (`<xr-name>-<12 hex>`), so collisions are unlikely, but two same-named Workspaces in different namespaces would share one state. Never set a fixed name or external-name in the composition. The workspace name is also used as a label value, so keep XR names under about 50 characters.
- **Locking** [V]: a `Lease` named `lock-tfstate-{workspace}-{suffix}`, no expiry. The provider's plan runs with `-lock=false`; apply and destroy take the lock. Sources: [`client.go` L153-L212, L341-L347](https://github.com/opentofu/opentofu/blob/v1.13.10/internal/backend/remote-state/kubernetes/client.go#L153-L212), [`opentofu.go` L546](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/opentofu/opentofu.go#L546).
- **On delete** [V]: once the Workspace is being deleted and `tofu state list` is empty, the provider runs `tofu workspace delete`, which removes the state Secret and the Lease. Sources: [`workspace.go` L428-L433](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L428-L433), [`client.go` L126-L150](https://github.com/opentofu/opentofu/blob/v1.13.10/internal/backend/remote-state/kubernetes/client.go#L126-L150). [I] If the Workspace is deleted without the `Delete` policy, the state Secret stays behind.
- **Size** [V]: the backend gzips the state before storing it (annotation `encoding: gzip`), and the ceiling is the Kubernetes Secret limit: "This backend is limited by Kubernetes' maximum Secret size of 1MB". Sources: [`client.go` L86-L123, L349-L360](https://github.com/opentofu/opentofu/blob/v1.13.10/internal/backend/remote-state/kubernetes/client.go#L86-L123), [backend docs](https://opentofu.org/docs/language/settings/backends/kubernetes/), [Kubernetes Secret size](https://kubernetes.io/docs/concepts/configuration/secret/#restriction-data-size).
- **Will this module fit** [I]: probably, with room. The state holds the ~72 KB of manifests several times over (both `talos_machine_configuration` data sources, the apply resource's input and result, the VM's base64 custom data). My arithmetic puts it around half a megabyte uncompressed; YAML compresses well, so the stored size should be a fraction of that. This is an estimate, not a measurement; see "Not verified".

### 5. Azure credentials for `azurerm` inside the provider pod

What `azurerm` 5.x needs [V]:
- A subscription id: "The `subscription_id` property is required when performing a plan or apply operation", from the provider block or `ARM_SUBSCRIPTION_ID`. Mandatory since 4.0. Sources: [provider docs](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/website/docs/index.html.markdown), [4.0 upgrade guide](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/website/docs/guides/4.0-upgrade-guide.html.markdown).
- New in 5.0: `resource_provider_registrations` defaults to `none`, so the provider no longer registers `Microsoft.Compute`, `Microsoft.Network` and the rest. They must already be registered in the subscription. Source: [5.0 upgrade guide](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/website/docs/guides/5.0-upgrade-guide.html.markdown).

Ways to supply the settings:

1. **Environment on the provider pod, through a `DeploymentRuntimeConfig`.** [V] `tofu` inherits the provider process's environment ([`opentofu.go` L178-L189, L549-L551](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/opentofu/opentofu.go#L178-L189)). The runtime container is named `package-runtime`; the same object can set pod labels and service account annotations ([Runtime configuration](https://docs.crossplane.io/v2.5/packages/providers/#runtime-configuration)). One identity for every Workspace.
   - **AKS workload identity**: `ARM_USE_AKS_WORKLOAD_IDENTITY=true`, `ARM_USE_CLI=false`, `ARM_SUBSCRIPTION_ID`; `ARM_CLIENT_ID` only "if the service account is not annotated with the relevant client ID"; "The tenant ID will be detected from the environment". Needs the pod label `azure.workload.identity/use: "true"` and the service account annotation `azure.workload.identity/client-id`. [V] [azurerm AKS workload identity guide](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/website/docs/guides/aks_workload_identity.html.markdown). [I] The federated credential's subject names the service account, and Crossplane generates that name per provider revision, so pin it with `serviceAccountTemplate.metadata.name`.
   - **Service principal**: `ARM_CLIENT_ID`, `ARM_CLIENT_SECRET`, `ARM_TENANT_ID`, `ARM_SUBSCRIPTION_ID`, the secret taken from a Kubernetes Secret with an ordinary `valueFrom`. [V] [client secret guide](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/website/docs/guides/service_principal_client_secret.html.markdown).
2. **Per-Workspace `env`.** [V] Literal values, or `secretKeyRef`/`configMapKeyRef` in the Workspace's own namespace. Suits per-tenant identities; the Secret must exist in each tenant namespace.
3. **ProviderConfig `credentials` (files).** [V] Each entry is written into the working directory under `filename`. `source` can be `Secret`, `Environment` (copies a provider-pod environment variable into a file) or `Filesystem`. To use one with `azurerm` without a second provider block, point `ARM_CLIENT_SECRET_FILE_PATH` (and `ARM_CLIENT_ID_FILE_PATH`) at the file name. Source: [provider docs](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/website/docs/index.html.markdown). [I] This keeps one central Secret referenced from a ClusterProviderConfig; not tested.

The provider's own Azure example (tfvars file plus a `provider "azurerm"` block in `configuration`) names the file `opentofu.tfvars.json`. OpenTofu auto-loads only `terraform.tfvars`, `terraform.tfvars.json` and `*.auto.tfvars(.json)` ([docs](https://opentofu.org/docs/language/values/variables/#variable-definitions-tfvars-files)), so that example probably does not work as written. [I] It does not suit this repo anyway.

### 6. Outputs and the kubeconfig

- **`status.atProvider.outputs`**: non-sensitive outputs only. For `examples/azure-vm` that is `public_ip`. [V] [`workspace.go` L673-L687](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L673-L687).
- **Connection Secret**: every output, sensitive or not. The key is the output name; string outputs are stored raw, others as JSON. For this repo: `kubeconfig`, `talosconfig`, `public_ip`. [V] [`workspace.go` L617-L629](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L617-L629).
- **Namespace**: the Workspace's own. [V] v1.0.0 notes: "`spec.writeConnectionSecretToRef` ... in namespace-scoped MRs are now **local secret references**".
- **Stale keys**: since v1.2.0 every key that is no longer an output is removed from the Secret, including keys added by hand. [V] [v1.2.0 notes](https://github.com/upbound/provider-opentofu/releases/tag/v1.2.0).
- **XR connection secrets in v2**: removed. [V] "Crossplane v1 included a feature that automatically created connection details for XRs. Crossplane v2 removes this feature **for XRs only**. Managed Resources (MRs) aren't affected by this change and still support connection details via their `writeConnectionSecretToRef` field."
- **The documented pattern**: "include a Kubernetes `Secret` resource in your Composition that aggregates the connection details from other resources and exposes them for the XR." Either write the Secret yourself (function-go-templating reads `$.observed.resources.<name>.connectionDetails.<key>`, already base64), or let function-patch-and-transform build it from each resource's `connectionDetails` list and a top-level `writeConnectionSecretToRef` in the function input. The Secret carries the label `crossplane.io/composite=<xr-name>`. [V] [Connection details composition](https://docs.crossplane.io/v2.5/guides/connection-details-composition/).

### 7. Reconcile behaviour

**What runs each reconcile** [V] ([`workspace.go` L177-L387, L414-L472](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L177-L387)):
1. Fetch the module, if the pull policy says so.
2. Write credentials files, `crossplane-provider-config.tf` and the backend file.
3. Compute an MD5 over the working directory (excluding `./.git` and `./.terraform/providers`). If it equals `status.atProvider.checksum`, skip init; otherwise `tofu init -input=false -no-color`.
4. `tofu workspace select <name>`, or `workspace new`.
5. `tofu plan -no-color -input=false -detailed-exitcode -lock=false`.
6. `tofu state list`, `tofu output -json`.
7. If the plan had a diff, or nothing exists yet: `tofu apply -no-color -auto-approve -input=false`.

So init is not run every time, plan is, and apply runs whenever plan reports a diff. Drift is re-applied automatically; the [Quickstart](https://github.com/upbound/provider-opentofu/blob/v1.2.0/docs/monolith/Quickstart.md) calls this "automatic drift correction".

**Flags and defaults** [V] ([`main.go` L64-L75](https://github.com/upbound/provider-opentofu/blob/v1.2.0/cmd/provider/main.go#L64-L75)); each can also be set as an environment variable:

| Flag | Default | Meaning |
|---|---|---|
| `--poll` | `10m` | how often each Workspace is planned |
| `--poll-jitter` | `1m` | plus or minus |
| `--timeout` | `20m` | all `tofu` work in one reconcile |
| `--max-reconcile-rate` | `1` | concurrent reconciles per controller, and the global rate limit |
| `--graceful-shutdown-timeout` | `30s` | wait for in-flight reconciles on SIGTERM, then cancel them |
| `--sync` | `1h` | cache resync |
| `--leader-election` | `false` | |
| `--enable-management-policies` | `true` | |
| `--enable-secret-cache` | `true` | |

- Per-Workspace overrides come from crossplane-runtime annotations: `crossplane.io/poll-interval`, `crossplane.io/reconcile-requested-at`, `crossplane.io/paused`. [V] [Managed resources](https://docs.crossplane.io/v2.5/managed-resources/managed-resources/#poll-interval), [`reconciler.go` L944-L955](https://github.com/crossplane/crossplane-runtime/blob/v2.5.0/pkg/reconciler/managed/reconciler.go#L944-L955).
- Set flags through a `DeploymentRuntimeConfig`. The provider docs still show `ControllerConfig`, which Crossplane v2 removed.

**When `Ready=True`** [V]: set in Observe when the plan has no diff, and after a successful apply. After the first apply the reconciler marks the resource `Creating` and requeues; the next plan, if empty, sets `Ready=True`. For this module that means the bootstrap and the health check passed. There is a long-standing TODO to derive readiness from an output instead. [`workspace.go` L459-L464, L514-L521](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L459-L464).

**Apply outlives the timeout** [V]: the context expires, `tofu` receives SIGTERM, the provider waits for it to exit and reports "shutdown while running tofu command". The README still warns: "the underlying `tofu` process will be killed. You will potentially lose state and leak resources." [I] After a clean exit the state has whatever finished, the next reconcile sees resources in state and runs apply again, so a timeout is recoverable. Raise `--timeout` anyway: init, plan, apply and a health wait of up to 10 minutes share the 20 minutes.

**Provider pod restarts mid-apply**: see finding 2. [V] OpenTofu persists state to the backend every 20 seconds during an apply ([`TF_STATE_PERSIST_INTERVAL`](https://opentofu.org/docs/cli/config/environment-variables/#tf_state_persist_interval)), so partial state is usually there. [I] What is left to fix by hand is the Lease and, if it was the first apply, the create-pending annotation. A user of provider-terraform reports running a cron job to delete orphaned leases after pod restarts ([provider-terraform #291](https://github.com/crossplane-contrib/provider-terraform/issues/291)).

**How errors surface** [V]:
- Condition `Synced=False`, reason `ReconcileError`. The message is the first `Error:` line from `tofu` plus the whole stderr as a gzip+base64 string: "To see the full error run: echo \"...\" | base64 -d | gunzip". [`opentofu.go` L50-L65](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/opentofu/opentofu.go#L50-L65).
- Warning events: `CannotConnectToProvider`, `CannotObserveExternalResource`, `CannotCreateExternalResource`, `CannotUpdateExternalResource`, `CannotDeleteExternalResource` ([`reconciler.go` L82-L93](https://github.com/crossplane/crossplane-runtime/blob/v2.5.0/pkg/reconciler/managed/reconciler.go#L82-L93)).
- `spec.forProvider.enableTofuCLILogging: true` writes `tofu` output to the provider pod's log: plan only when there is a diff or an error, apply and destroy always.
- "The provider won't emit an event until _after_ it has successfully applied the module, which can take a long time." During a long first apply the Workspace shows nothing.
- Open requests for better visibility: [#118](https://github.com/upbound/provider-opentofu/issues/118), [#58](https://github.com/upbound/provider-opentofu/issues/58) (the reporter could not get `TF_LOG=DEBUG` output).

**Data source fails at plan time later** [V]: Observe returns "cannot diff (i.e. plan) tofu configuration". The Workspace gets `Synced=False` and a `CannotObserveExternalResource` event; `Ready` keeps its last value; apply is not attempted; the reconcile is retried with 1s to 60s backoff. For this module each attempt blocks for the health check's 10-minute timeout first (finding 3).

**One more automatic apply to expect** [V]: `talos_cluster_kubeconfig` plans a regeneration once the client certificate is within `certificate_renewal_duration` (default `720h`) of expiry. [I] The provider will then apply on its own and the kubeconfig in the connection Secret changes. That is useful, but consumers must re-read the Secret. Source: [`talos_cluster_kubeconfig_resource.go` L150-L154, L434-L443](https://github.com/siderolabs/terraform-provider-talos/blob/v0.12.0/pkg/talos/talos_cluster_kubeconfig_resource.go#L434-L443).

### 8. Delete

- **Delete runs destroy** [V]: `tofu destroy -no-color -auto-approve -input=false` plus `destroyArgs`. [`workspace.go` L524-L537](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L524-L537), [`opentofu.go` L623-L666](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/opentofu/opentofu.go#L623-L666).
- **Sequence** [V]: plan (a failure is ignored once the resource is being deleted), `state list`; if resources remain, destroy and requeue; when none remain, `tofu workspace delete`, remove the connection Secret, drop the finalizer. [`workspace.go` L395-L433](https://github.com/upbound/provider-opentofu/blob/v1.2.0/internal/controller/namespaced/workspace/workspace.go#L395-L433), [`reconciler.go` L1340-L1390](https://github.com/crossplane/crossplane-runtime/blob/v2.5.0/pkg/reconciler/managed/reconciler.go#L1340-L1390).
- **Destroy fails** [V]: condition `Ready=False` reason `Deleting`, `Synced=False` with "delete failed: cannot destroy tofu configuration: ...", event `CannotDeleteExternalResource`, retried with backoff without limit. The Workspace and its finalizer stay. [I] A partial destroy is kept in state and the next attempt continues. Removing the finalizer by hand leaks the Azure resources and the state Secret.
- **ProviderConfig removed first** [V]: every reconcile, deletes included, starts by resolving the ProviderConfig; without it Connect fails with "cannot get provider config" and nothing is destroyed. A namespaced `ProviderConfig` is protected by the usual `in-use.crossplane.io` finalizer; `ClusterProviderConfig` is not (finding 9).
- **Credentials Secret removed first** [V]: Connect fails with "cannot get credentials" (ProviderConfig credentials) or "cannot resolve variables" (Workspace `env`). The Workspace stays until the Secret is back.
- **Namespace deletion** [V]: fixed in v1.2.0. Before, a namespace with namespaced Workspaces hung in `Terminating` ([#231](https://github.com/upbound/provider-opentofu/issues/231)). Do not run older versions with namespaced Workspaces.
- **Policies** [V]: the namespaced Workspace has `managementPolicies` only (`Observe`, `Create`, `Update`, `Delete`, `LateInitialize`, `*`). `deletionPolicy` exists only on the legacy cluster-scoped kind. To keep the VM when the object is deleted, leave `Delete` out. [CRD L234-L256](https://github.com/upbound/provider-opentofu/blob/v1.2.0/package/crds/opentofu.m.upbound.io_workspaces.yaml#L234-L256).

### 9. Provider binaries and network

- **When providers are fetched** [V]: at `tofu init`, which runs on a Workspace's first reconcile and whenever the working-directory checksum changes. Not on every reconcile.
- **Plugin cache** [V]: on by default. The image sets `TF_PLUGIN_CACHE_DIR=/tofu/plugin-cache`; ProviderConfig `pluginCache` defaults to true. Turning it off "increases memory consumption significantly" and makes each Workspace download its own copy. Sources: [Dockerfile L6-L8](https://github.com/upbound/provider-opentofu/blob/v1.2.0/cluster/images/provider-opentofu/Dockerfile#L6-L8), [Configuration.md, Provider Plugin Cache](https://github.com/upbound/provider-opentofu/blob/v1.2.0/docs/monolith/Configuration.md#provider-plugin-cache-enabled-by-default). OpenTofu itself says the cache "makes a best effort to be concurrency safe" ([docs](https://opentofu.org/docs/cli/config/config-file/#provider-plugin-cache)); the provider adds its own lock on top (finding 3).
- **Persistence** [V]: `/tofu` is in the container's writable layer. After a pod restart every Workspace re-clones its module and re-runs init, and the providers are downloaded again once. The docs list "Persistent storage: Recommend PVC for `/tofu` directory" under future enhancements and call it "manual setup". There is no official example. State is not affected as long as a remote backend is used.
- **Mirror and air gap** [V]: supply a CLI configuration file as a ProviderConfig credential named `.tofurc`; init runs with `TF_CLI_CONFIG_FILE=./.tofurc`. That file can hold `provider_installation` with `network_mirror` or `filesystem_mirror`. Sources: [Configuration.md, `.tofurc`](https://github.com/upbound/provider-opentofu/blob/v1.2.0/docs/monolith/Configuration.md#tofurc-repository-support), [provider installation](https://opentofu.org/docs/cli/config/config-file/#provider-installation). Without a mirror the pod needs `registry.opentofu.org`, the providers' release hosts, and the git host.
- **Pod resources**: no official sizing. [V] The README says raising `--max-reconcile-rate` "will potentially cause the provider to use up to the same number of CPUs". One user measured, for ten Workspaces with the cache on, about 40 MB idle and 400 to 500 MB peaks; with the cache off, 500 MB idle and over 3 GB peaks ([#55](https://github.com/upbound/provider-opentofu/issues/55)). `azurerm` is a large provider, so expect more.
- **Processes** [V]: before v1.2.0 git child processes piled up as zombies until the pod hit its PID limit ([#74](https://github.com/upbound/provider-opentofu/issues/74), [#56](https://github.com/upbound/provider-opentofu/issues/56)). v1.2.0 adds a reaper. Another reason not to run older versions.
- **Network model**: everything happens in the one provider pod in the Crossplane namespace (finding 8). There is no per-Workspace pod, sidecar or proxy. The pod needs: the management cluster's API server (state, locks), the git host, the provider registry, Azure Resource Manager and login endpoints, and TCP 50000 and 6443 on each VM's public address. `data.talos_cluster_health` is given the public address as its endpoint and the private address as the control-plane node, as it is today from a workstation.

### 10. Known issues

provider-opentofu:

| Issue | State | Why it matters here |
|---|---|---|
| [#120](https://github.com/upbound/provider-opentofu/issues/120) plugin cache locking | open, no reply | applies and inits block each other even with a higher reconcile rate |
| [#202](https://github.com/upbound/provider-opentofu/issues/202) `GIT_CRED_DIR` is process-wide | open, PR unmerged | git tokens shared across ProviderConfigs |
| [#117](https://github.com/upbound/provider-opentofu/issues/117) migration to crossplane-contrib | open, no reply | who will host and govern this |
| [#118](https://github.com/upbound/provider-opentofu/issues/118), [#58](https://github.com/upbound/provider-opentofu/issues/58) visibility and debugging | open | you cannot see a plan before it is applied |
| [#66](https://github.com/upbound/provider-opentofu/issues/66) GitHub App credentials | open | private repo access means a personal access token |
| [#231](https://github.com/upbound/provider-opentofu/issues/231) namespace deletion hangs | fixed in v1.2.0 | namespaced Workspaces |
| [#196](https://github.com/upbound/provider-opentofu/issues/196) commands ignored the reconcile context | fixed in v1.2.0 | timeouts and shutdown |
| [#121](https://github.com/upbound/provider-opentofu/issues/121) graceful shutdown timeout | fixed in v1.2.0 | long applies |
| [#74](https://github.com/upbound/provider-opentofu/issues/74) zombie git processes | fixed in v1.2.0 | pod stops forking after a few days |
| [#141](https://github.com/upbound/provider-opentofu/issues/141) stale connection secret keys | fixed in v1.2.0 | kubeconfig Secret |
| [#135](https://github.com/upbound/provider-opentofu/issues/135) stuck without a backend block | closed, by design | state |
| [#130](https://github.com/upbound/provider-opentofu/issues/130) wrong bundled OpenTofu version | fixed in v1.1.12 | release quality |
| [#55](https://github.com/upbound/provider-opentofu/issues/55) memory | closed | keep the plugin cache on |

Everything fixed "in v1.2.0" is under three weeks old. v1.2.0 is the first version worth running with namespaced Workspaces.

provider-terraform (same code lineage):

| Issue | State | Why it matters here |
|---|---|---|
| [#225](https://github.com/crossplane-contrib/provider-terraform/issues/225) graceful SIGTERM | closed as stale | describes the stuck create-pending annotation after a restart and names `WithDeterministicExternalName` as the fix; provider-opentofu has not adopted it |
| [#193](https://github.com/crossplane-contrib/provider-terraform/issues/193) retry backoff not configurable | closed as stale | failing Workspaces retry every minute |
| [#197](https://github.com/crossplane-contrib/provider-terraform/issues/197) init on every reconcile | closed as stale | happens when a module pulls another module from git with `-upgrade`; relevant to the Inline pattern |
| [#291](https://github.com/crossplane-contrib/provider-terraform/issues/291) orphan leases, sharding, cache PVC | closed as stale | a 400-Workspace user's list of workarounds |
| [#362](https://github.com/crossplane-contrib/provider-terraform/issues/362) shard across replicas | open | one pod is the ceiling; replicas do not help |

Secrets in state: no issue filed; it is how OpenTofu works. OpenTofu has state encryption if the plain Secret is not acceptable; not examined here.

### 11. The composition

- **XRD**: `apiVersion: apiextensions.crossplane.io/v2`, `scope: Namespaced` (the v2 default). No claims: "The new namespaced and cluster scoped XRs in Crossplane v2 don't support claims." [V] [What's new](https://docs.crossplane.io/v2.5/whats-new/), [XRDs](https://docs.crossplane.io/v2.5/composition/composite-resource-definitions/).
- **Composition**: `apiVersion: apiextensions.crossplane.io/v1`, `mode: Pipeline`. The old `spec.resources` style is removed in v2. [V] same pages.
- **Function**: function-patch-and-transform is enough and is the smallest. It copies XR fields into `spec.forProvider.varmap`, copies `status.atProvider.outputs.public_ip` back to the XR, treats a composed resource as ready when its `Ready` condition is `True`, and builds the XR's connection Secret. function-go-templating is the choice only if you need conditionals or loops. [V] [function-patch-and-transform guide](https://docs.crossplane.io/v2.5/guides/function-patch-and-transform/), [connection details guide](https://docs.crossplane.io/v2.5/guides/connection-details-composition/).
- **Latest function releases** [V]: function-patch-and-transform v0.11.3, function-go-templating v0.13.3 (both 2026-11-24), function-auto-ready v0.7.5 (2026-11-27).
- **Prefer `varmap` to `vars`**: `vars` is a list, so patches address it by index (`spec.forProvider.vars[0].value`), and every value is a string. `varmap` takes named keys and keeps numbers as numbers.
- **Names**: `name` and `resource_group_name` must be unique per subscription, and XRs in different namespaces can share a name. Build them from namespace plus name.
- **The provider has no v2 composition example.** Its composition examples are v1-style. The example below adapts the provider's namespaced Workspace and ClusterProviderConfig examples and Crossplane's connection-details example.

### 12. Is there a Crossplane provider for Talos?

Yes, two. Neither changes the decision.

**[`crossplane-contrib/provider-talos`](https://github.com/crossplane-contrib/provider-talos)** [V]
- Hand-written (not upjet), using the Talos Go SDK directly. Its README opens: "This provider is a work in progress."
- Kinds: `Secrets`, `Configuration`, `ConfigurationApply`, `Bootstrap`, `ClusterHealth`, `Kubeconfig`, `FactorySchematic`, all `v1alpha1`.
- Maintainers: two people (one at Upbound, one at a consultancy). 6 stars. Tags to v0.2.1. Last commit 2026-05-26, nearly seven months ago. No GitHub releases; packages are on `ghcr.io` and `xpkg.crossplane.io`.
- **All its kinds are cluster-scoped**, and it is built on crossplane-runtime v1.20.0. A namespaced XR cannot compose them.
- Built against Talos machinery v1.11.0; this repo targets Talos v1.14.

**[`inc4-ops/provider-talos`](https://github.com/inc4-ops/provider-talos)** [V]
- upjet v2.5.0 over `terraform-provider-talos` v0.12.0, namespaced kinds only, needs Crossplane v2.4+.
- One author, eleven commits over two days (2026-09-27 and 28), tag v0.0.1, no stars, built for that organisation's Hetzner platform.
- Covers `ConfigurationApply`, `Cluster`, `Kubeconfig`, `FactorySchematic`. It leaves out machine secrets and machine config rendering on purpose, so something else must produce those.
- Its README says "There is no drift detection" and lists eleven rules "the provider cannot enforce", including one worth knowing whatever we choose: the upstream Talos provider first tries the apply over an unauthenticated connection, so "A node in maintenance mode, or anything on the path that impersonates one, receives the full machine config, including every CA key."

Why wrapping OpenTofu still wins [I]: this repo's Talos logic already exists as a tested OpenTofu module, including the custom-data size check, the base/full config split and the replace-on-new-VM triggers. With either Talos provider that logic would have to be rebuilt as compositions, the Azure half would need a second provider, and both Talos providers are far less mature than provider-opentofu. A Talos provider would give per-step status and no shared OpenTofu worker, which is not worth that cost today.

## 4. Untested example

**Untested.** Assembled from the provider's namespaced examples ([Workspace](https://github.com/upbound/provider-opentofu/blob/v1.2.0/examples/namespaced/workspace-remote-pull-policy-entrypoint.yaml), [ClusterProviderConfig](https://github.com/upbound/provider-opentofu/blob/v1.2.0/examples/namespaced/clusterproviderconfig.yaml)) and Crossplane's connection-details example ([XRD](https://github.com/crossplane/docs/blob/8133c6abde0a9f3bac549d9ddcb055903fc90f02/content/v2.5/manifests/guides/connection-details-composition/xrd.yaml), [Composition](https://github.com/crossplane/docs/blob/8133c6abde0a9f3bac549d9ddcb055903fc90f02/content/v2.5/manifests/guides/connection-details-composition/composition-patch-and-transform.yaml)), adapted to `examples/azure-vm`. Placeholders are in capitals. It was never applied to a cluster and never rendered with `crossplane render`.

It uses `examples/azure-vm` as it is. Section 2 argues for a dedicated root module instead (no `talosconfig` output, `wait_for_health` exposed).

```yaml
# --- Packages -------------------------------------------------------------
apiVersion: pkg.crossplane.io/v1
kind: Function
metadata:
  name: function-patch-and-transform
spec:
  package: xpkg.crossplane.io/crossplane-contrib/function-patch-and-transform:v0.11.3
---
apiVersion: pkg.crossplane.io/v1
kind: Function
metadata:
  name: function-auto-ready
spec:
  package: xpkg.crossplane.io/crossplane-contrib/function-auto-ready:v0.7.5
---
apiVersion: pkg.crossplane.io/v1beta1
kind: DeploymentRuntimeConfig
metadata:
  name: provider-opentofu
spec:
  serviceAccountTemplate:
    metadata:
      # Pinned, so the Azure federated credential's subject stays valid across
      # provider upgrades: system:serviceaccount:crossplane-system:provider-opentofu
      name: provider-opentofu
      annotations:
        azure.workload.identity/client-id: MANAGED-IDENTITY-CLIENT-ID
  deploymentTemplate:
    spec:
      selector: {}
      template:
        metadata:
          labels:
            azure.workload.identity/use: "true"
        spec:
          # Longer than --graceful-shutdown-timeout, so a running apply can stop cleanly.
          terminationGracePeriodSeconds: 1500
          containers:
            - name: package-runtime   # the name Crossplane gives the provider container
              args:
                - --max-reconcile-rate=4
                - --timeout=45m
                - --poll=30m
                - --graceful-shutdown-timeout=20m
              env:
                - name: ARM_USE_AKS_WORKLOAD_IDENTITY
                  value: "true"
                - name: ARM_USE_CLI
                  value: "false"
                - name: ARM_SUBSCRIPTION_ID
                  value: SUBSCRIPTION-ID
---
apiVersion: pkg.crossplane.io/v1
kind: Provider
metadata:
  name: provider-opentofu
spec:
  package: xpkg.upbound.io/upbound/provider-opentofu:v1.2.0
  runtimeConfigRef:
    name: provider-opentofu
---
# --- Provider configuration ----------------------------------------------
apiVersion: opentofu.m.upbound.io/v1beta1
kind: ClusterProviderConfig
metadata:
  name: talos-azure
spec:
  # Only for a private repository: a git credential-store file,
  # one line: https://USER:TOKEN@GIT-HOST
  credentials:
    - filename: .git-credentials   # exactly this name
      source: Secret
      secretRef:
        namespace: crossplane-system
        name: git-credentials
        key: .git-credentials
  # Backend only. The root module already has its own provider "azurerm" block.
  configuration: |
    terraform {
      backend "kubernetes" {
        secret_suffix     = "talos-azure"
        namespace         = "crossplane-system"
        in_cluster_config = true
      }
    }
---
# --- API -------------------------------------------------------------------
apiVersion: apiextensions.crossplane.io/v2
kind: CompositeResourceDefinition
metadata:
  name: talosmachines.EXAMPLE.ORG
spec:
  group: EXAMPLE.ORG
  names:
    kind: TalosMachine
    plural: talosmachines
  scope: Namespaced
  versions:
    - name: v1alpha1
      served: true
      referenceable: true
      schema:
        openAPIV3Schema:
          type: object
          properties:
            spec:
              type: object
              properties:
                location:
                  type: string
                  default: westeurope
                vmSize:
                  type: string
                moduleRef:
                  description: >-
                    Git tag of the module. It also selects the image version
                    (versions.json at that tag). Changing it on an existing
                    machine replaces the VM.
                  type: string
                  default: v0.1.0
                writeConnectionSecretToRef:
                  type: object
                  properties:
                    name:
                      type: string
            status:
              type: object
              properties:
                publicIP:
                  type: string
---
apiVersion: apiextensions.crossplane.io/v1
kind: Composition
metadata:
  name: talosmachines-azure
spec:
  compositeTypeRef:
    apiVersion: EXAMPLE.ORG/v1alpha1
    kind: TalosMachine
  mode: Pipeline
  pipeline:
    - step: workspace
      functionRef:
        name: function-patch-and-transform
      input:
        apiVersion: pt.fn.crossplane.io/v1beta1
        kind: Resources
        # The XR's own Secret. Named by spec.writeConnectionSecretToRef.name if
        # set, otherwise generated; find it by label crossplane.io/composite=<xr>.
        writeConnectionSecretToRef:
          patches:
            - type: FromCompositeFieldPath
              fromFieldPath: spec.writeConnectionSecretToRef.name
              toFieldPath: name
        resources:
          - name: machine
            base:
              apiVersion: opentofu.m.upbound.io/v1beta1
              kind: Workspace
              spec:
                providerConfigRef:
                  kind: ClusterProviderConfig
                  name: talos-azure
                forProvider:
                  source: Remote
                  # No //subdir here: it would drop the rest of the repository.
                  module: git::https://GIT-HOST/ORG/REPO.git?ref=v0.1.0
                  entrypoint: examples/azure-vm
                  remotePullPolicy: IfNotPresent
                  varmap:
                    # The management cluster's egress address.
                    admin_cidr: 203.0.113.10/32
                    gallery_image_definition_id: /subscriptions/SUBSCRIPTION-ID/resourceGroups/RG/providers/Microsoft.Compute/galleries/GALLERY/images/DEFINITION
                writeConnectionSecretToRef:
                  name: placeholder   # patched below
            patches:
              - type: FromCompositeFieldPath
                fromFieldPath: spec.moduleRef
                toFieldPath: spec.forProvider.module
                transforms:
                  - type: string
                    string:
                      type: Format
                      fmt: "git::https://GIT-HOST/ORG/REPO.git?ref=%s"
              - type: CombineFromComposite
                combine:
                  variables:
                    - fromFieldPath: metadata.namespace
                    - fromFieldPath: metadata.name
                  strategy: string
                  string:
                    fmt: "%s-%s"
                toFieldPath: spec.forProvider.varmap.name
              - type: CombineFromComposite
                combine:
                  variables:
                    - fromFieldPath: metadata.namespace
                    - fromFieldPath: metadata.name
                  strategy: string
                  string:
                    fmt: "rg-%s-%s"
                toFieldPath: spec.forProvider.varmap.resource_group_name
              - type: FromCompositeFieldPath
                fromFieldPath: spec.location
                toFieldPath: spec.forProvider.varmap.location
              - type: FromCompositeFieldPath
                fromFieldPath: spec.vmSize
                toFieldPath: spec.forProvider.varmap.vm_size
              - type: FromCompositeFieldPath
                fromFieldPath: metadata.name
                toFieldPath: spec.writeConnectionSecretToRef.name
                transforms:
                  - type: string
                    string:
                      type: Format
                      fmt: "%s-workspace"
              - type: ToCompositeFieldPath
                fromFieldPath: status.atProvider.outputs.public_ip
                toFieldPath: status.publicIP
            # The Workspace's Secret also holds talosconfig; only the kubeconfig
            # is copied to the XR's Secret.
            connectionDetails:
              - name: kubeconfig
                type: FromConnectionSecretKey
                fromConnectionSecretKey: kubeconfig
    - step: ready
      functionRef:
        name: function-auto-ready
---
# --- One machine -----------------------------------------------------------
apiVersion: EXAMPLE.ORG/v1alpha1
kind: TalosMachine
metadata:
  namespace: team-a
  name: build-01
spec:
  vmSize: Standard_D4s_v5
  writeConnectionSecretToRef:
    name: build-01-kubeconfig
  crossplane:
    # Keep this machine on the composition revision it was created with.
    compositionUpdatePolicy: Manual
```

What to expect if it works [I]: `kubectl -n team-a get talosmachine build-01` turns Ready after the first apply and one more empty plan; `kubectl -n team-a get secret build-01-kubeconfig -o jsonpath='{.data.kubeconfig}' | base64 -d` gives the kubeconfig; the namespace also holds `build-01-workspace` with `kubeconfig`, `talosconfig` and `public_ip`; `crossplane-system` holds `tfstate-<workspace-name>-talos-azure`.

## 5. Not verified

Nothing was executed, so every statement about how this module behaves under the provider is a reading of source and docs. In particular:

1. **Whether this module's steady-state plan is empty.** If `tofu plan -detailed-exitcode` returns 2 with nothing changed (for example from the health data source or the `terraform_data` resources), the provider will apply on every poll. To confirm: apply `examples/azure-vm` locally with OpenTofu 1.13, then run `tofu plan -detailed-exitcode` twice and check for exit code 0.
2. **State size.** My half-megabyte figure is arithmetic. To confirm: on an existing deployment, `tofu state pull | gzip -c | wc -c`, and compare with 1,048,576.
3. **The health check blocking plan and destroy for 10 minutes on an unreachable node, and `-refresh=false` avoiding it on destroy.** Inferred from the Talos provider's timeout default and OpenTofu's destroy-plan comment. To confirm: stop the VM, then time `tofu plan` and `tofu destroy` with and without `-refresh=false`.
4. **The stuck create-pending annotation and the leftover Lease after a pod kill.** Read from crossplane-runtime and the backend source; the README and a provider-terraform issue describe the same thing. **Since tested: see section 6, results 10 to 12.** The annotation part holds on v1.2.0; the Lease part holds only before v1.2.0.
5. **How `tofu` and the azurerm and talos providers behave on SIGTERM mid-apply**, and how long they take to exit. **Partly tested in section 6, result 11**, with a test module only: `tofu` stopped within 20 s and released its lock, and the longer grace periods from the example did not let the apply finish. The azurerm and talos providers were not part of the trial.
6. **Upbound's package policy wording.** I read that page and the Marketplace page through an automated page reader that summarises, so the quotes may not be exact, and the "Upbound Official" label, the "Crossplane 2.0+" compatibility line and any vulnerability counts come from the same reader. The registry probe is first-hand. To confirm: read [the policy page](https://docs.upbound.io/manuals/packages/policies/) directly, and ask Upbound whether the 12-month window will be enforced for this package and whether it will move to crossplane-contrib (issue #117 is unanswered).
7. **Whether v1.2.0 runs on Crossplane 2.0 to 2.4.** It is built against crossplane-runtime v2.5.0. One issue reporter ran v1.1.12 on Crossplane v2.0.0. To confirm: install on the management cluster's actual version.
8. **The old provider-terraform issue #239 comment** that explains why plan skips the lock. The link is dead (404).
9. **Pod CPU and memory for this workload.** No official figures; one user's numbers for a different workload. To confirm: measure during a first apply with `azurerm` loaded.
10. **A persistent volume at `/tofu`.** The docs mention it as manual setup with no example; ownership (UID 2000) and rollout behaviour with a single-writer volume are untested.
11. **SSH git URLs not working in the stock image.** Inferred from the Dockerfile's package list.
12. **The provider's Azure ProviderConfig example failing because of its tfvars file name.** Inferred from OpenTofu's auto-load rules.
13. **`ARM_CLIENT_SECRET_FILE_PATH` with a ProviderConfig credentials file.** Both halves are documented; the combination is untested.
14. **`ClusterProviderConfig` deletion not being blocked.** Inferred from the absence of a controller for that kind.
15. **`vars` versus `varmap` precedence.** Inferred from argument order.
16. **function-patch-and-transform alone marking the XR ready.** Its docs say so; Crossplane's example adds function-auto-ready and I kept it.
17. **crossplane-contrib/provider-talos and inc4-ops/provider-talos behaviour.** I read their READMEs, CRDs and `go.mod`, not their controllers.
18. **The Sidero Labs post about the Cluster API providers** was taken as given and not re-read. In passing: `siderolabs/cluster-api-bootstrap-provider-talos` and `cluster-api-control-plane-provider-talos` are still in the `siderolabs` organisation and both show pushes on 2026-12-12. That neither confirms nor contradicts the post.

## 6. Trial on a throwaway cluster

Run on 2026-12-14, after the reading above, on a local `kind` cluster that was deleted afterwards. Everything here was observed, not inferred.

**Setup**

| Thing | Version |
|---|---|
| kind / Kubernetes | v0.33.0 / v1.37.0 |
| Crossplane | 2.5.0 (Helm chart) |
| provider-opentofu | v1.1.4 (OpenTofu 1.10.0) for results 1 to 10, then v1.2.0 (OpenTofu 1.13.10) |
| function-patch-and-transform, function-auto-ready | v0.9.0, v0.5.0 |

The test module creates no cloud resources: a `random_password` returned as a sensitive output and a `time_sleep` whose length is a variable, so an apply can be made to take as long as needed. It is laid out like this repo: a root in `examples/root` calls `../../modules/inner`, which reads `../../versions.json`. An in-cluster git server served it at tag `v0.0.1`. State used the `kubernetes` backend in the Workspaces' own namespace.

**Not covered:** Azure, the Talos provider, this repo's real module, Azure credentials, drift re-apply, the health check, state size, and a pod restart during a destroy or a later apply.

**Results**

1. **The provider installs without a registry login.** Both v1.1.4 and v1.2.0 pulled anonymously from `xpkg.upbound.io`.
2. **`//subdir` fails, `entrypoint` works, and so does an inline wrapper.** The `//subdir` Workspace never synced: `Unable to evaluate directory symlink: lstat ../../modules: no such file or directory`. With `entrypoint: examples/root`, and with an inline root calling the git module, both the sibling module and `versions.json` resolved.
3. **Outputs.** The connection Secret holds every output, sensitive or not, under the output's name. Its type is `connection.crossplane.io/v1alpha1` and the Workspace owns it. `status.atProvider.outputs` holds the non-sensitive ones only.
4. **State.** Secret `tfstate-<workspace name>-<suffix>` and Lease `lock-tfstate-<workspace name>-<suffix>` in the backend's namespace. No extra RBAC was needed to keep state outside the Crossplane namespace. One `tfstate-default-<suffix>` Secret appears and stays.
5. **Delete runs destroy and cleans up.** The connection Secret, state Secret and Lease were gone 4 s after deleting an idle Workspace.
6. **One at a time by default, parallel when raised.** Three 45 s applies created together: all Ready after 152 to 157 s with the default `--max-reconcile-rate=1`, and after 53 s with `--max-reconcile-rate=5`. Six deletes at once took 40 s at rate 5.
7. **A provider restart with idle Workspaces is harmless.** They stayed Ready, the working directories were rebuilt, and the generated secret was unchanged, so state came back from the backend.
8. **The full path works.** A namespaced XRD (`apiextensions.crossplane.io/v2`) with a Pipeline composition produced a Workspace named `<xr name>-<12 hex>` and a Secret `<xr name>-kubeconfig`; the XR was Ready in about 35 s and an output was patched into its status. A machine with no `spec` at all is rejected (`spec: Required value`), so a name-only machine must be written with `spec: {}`.
9. **XR delete does not wait by default.** `kubectl delete` returned at once while the destroy was still running. `kubectl delete --cascade=foreground` waited 32 s, until the Workspace and its state were gone.
10. **An apply that outlives `--timeout`** (30 s limit, 90 s apply):
    - *v1.1.4:* the Workspace went silent. No conditions, no events, no `tofu` process, a held Lease, and `crossplane.io/external-create-pending` left on the object. After a provider restart it reported `cannot determine creation result - remove the crossplane.io/external-create-pending annotation if it is safe to proceed`.
    - *v1.2.0:* handled. `Synced=False` with `context deadline exceeded`, `external-create-failed` recorded, the Lease released, and automatic retries.
11. **The provider pod deleted 20 s into a first apply, on v1.2.0.** The Lease was released and an event said `context canceled`, but `external-create-pending` stayed and the Workspace stuck on `cannot determine creation result`. The same happened with `terminationGracePeriodSeconds: 180` and `--graceful-shutdown-timeout=150s`: the old pod was gone within 20 s and the apply did not finish. **So the long shutdown allowance in the example of section 4 does not prevent this.**
12. **A Workspace stuck that way cannot be deleted either.** It kept its finalizer for 31 minutes after the delete was requested.
13. **The fix, which worked every time:** remove the annotation (`kubectl annotate workspace NAME crossplane.io/external-create-pending-`), and before v1.2.0 also delete the `lock-tfstate-…` Lease. Then set `crossplane.io/reconcile-requested-at` to the current time, because removing the annotation did not by itself start a reconcile within 3 minutes. After that a stuck create completed and a stuck delete finished in 9 s.
14. **The plugin-cache lock is real (issue #120).** On v1.2.0 at rate 5, a 1 s Workspace created 15 s after a 60 s one became Ready only when the 60 s one did, 64 s after its own creation. With `pluginCache: false` on the ProviderConfig it was Ready in 17 s. Workspaces created at the same moment were not affected (result 6), because their inits all ran before any apply.

**What this changes in section 2**

- Finding 2: on v1.2.0 the Lease is released; only the annotation is left. Before v1.2.0 both are left. On any version the Workspace then blocks both its create and its delete until a person removes the annotation, and nothing found in the trial avoids that.
- Finding 3: confirmed, with the nuance in result 14. A machine requested while another is being created waits for that one's apply to finish, unless the plugin cache is off, which costs a provider download per Workspace.
- Finding 9: `kubectl delete --cascade=foreground` is a way to make a delete wait for the destroy without the alpha feature flag.
