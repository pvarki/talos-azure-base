# Talos Machines Through Crossplane Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `TalosMachine` resource in a management cluster creates a single-node Talos cluster in Azure inside one existing resource group and holds its kubeconfig in a Secret. Deleting the resource tears the machine down.

**Architecture:** A shared OpenTofu module (`modules/azure-talos-node`) builds one machine's Azure resources and calls the existing `modules/talos-single-node`. A thin root (`infra/machine`) wraps it for Crossplane, and a second root (`infra/management`) wraps it for the management VM. Nix renders the Crossplane manifests from one settings file, `machines.nix`: the XRD, a Composition with one provider-opentofu `Workspace` per machine, and the provider runtime with a token stand-in sidecar. Each Workspace fetches the repo from the private GitHub repo with a read-only token, pinned to a commit. One command, `scripts/machines.sh`, installs the manifests and runs the day-to-day procedures.

**Tech Stack:** Nix flake apps, Bash, OpenTofu/Terraform (azurerm `~> 5.16`, siderolabs/talos `~> 0.12.0`, hashicorp/time `~> 0.14`, hashicorp/tls `~> 4.4`), Crossplane 2.5.0, provider-opentofu v1.2.0, function-patch-and-transform v0.11.3, function-auto-ready v0.7.5, Python 3 standard library (token stand-in), the private GitHub repo as the module source, the repo's local QEMU Talos VM as the test management cluster.

**Spec:** `docs/superpowers/specs/2026-12-15-crossplane-talos-machines-design.md`. Read it before any task, together with sections 2 and 6 of `docs/research/2026-12-14-crossplane-opentofu.md`. Where the research note assumes a resource group per machine, the spec overrides it.

## Global Constraints

- Versions pinned in `versions.json`: `crossplane` `2.5.0`, `provider_opentofu` `v1.2.0`, `function_patch_and_transform` `v0.11.3`, `function_auto_ready` `v0.7.5`, plus `token_server_image` as `registry/repo:tag@sha256:…`. Never a provider-opentofu older than v1.2.0.
- API: group `cluster.opendefence.fi`, version `v1alpha1`, kind `TalosMachine`, plural `talosmachines`, `scope: Namespaced`. Every machine lives in namespace `machines`.
- Machine name: `^[a-z]([a-z0-9-]{0,38}[a-z0-9])?$` (1 to 40 characters).
- Per-machine Azure names: `<name>`, `<name>-vnet`, `<name>-snet`, `<name>-nsg`, `<name>-pip`, `<name>-nic`, OS disk `<name>-os`. DNS: A record `<name>`, CNAME `*.<name>` → `<name>.<zone>`, TTL 300.
- Tags on every taggable resource: `fi.fdf.pilvi.expires` (`YYYY-MM-DD`), `backup = "nobackup"`, `talos-machine = <name>`.
- Defaults: VM size `Standard_D4ads_v5`, OS disk 128 GB, expiry `2190h` after creation, region of the resource group.
- Secret `<name>-kubeconfig` in `machines`, keys `kubeconfig` and `talosconfig` (plus the non-sensitive outputs the provider writes).
- Nothing here creates, changes or deletes a resource group, a managed identity or a role assignment.
- The Workspace fetches `git::<moduleRepo>?ref=<commit>`, the whole repo at a 40-hex commit id, and sets `entrypoint`. Never the `//subdir` address form, never a tag or branch as the ref.
- Terraform code passes `fmt`, `validate` and `test` under both `terraform` and `tofu`. `required_version = ">= 1.7"`. Every root and tested module commits a `.terraform.lock.hcl` holding both `registry.terraform.io` and `registry.opentofu.org` entries, built like `examples/azure-vm/.terraform.lock.hcl` (same header comment).
- No secret in the repo or the Nix store. Neither token command (Azure, GitHub) takes its token as an argument, puts it in a process argument, or prints it.
- Azure is touched only in Tasks 3, 6 and 14, which run together with the owner using the owner's own `az login`. Every other task uses mocks, stubs or the local VM.
- From Task 11 on, the repo must be on GitHub (the owner creates it) and each commit under test pushed there, because the cluster fetches from it.
- Every procedure is a flake app with a task in `Taskfile.yml`. Scripts follow the existing ones: usage text in the header comment, `set -euo pipefail`, `say`/`die` helpers, run from the repo root.
- Bash tests live in `tests/test_*.sh`, use `tests/lib.sh`, play external tools with stubs under `_out/tmp`, and run inside `nix flake check`.
- Commits follow Conventional Commits.

## Review Focus

1. **A name or namespace Kubernetes accepts but this cannot use** (`ot.ter`, `9lives`, 41 characters, or a namespace other than `machines`). Expected: `kubectl apply` is refused with a message giving the rule, not a machine that silently never starts. The module also refuses bad names at plan time. Tests: Task 4 (module), Task 11 (cluster).
2. **Installing from a commit that is not on GitHub, or from a tree with uncommitted changes.** Machines created afterwards would default to code the cluster cannot fetch, and could then not be deleted. Expected: `install` refuses, naming `git commit` or `git push`. Test: Task 9.
3. **Settings left unset or unsafe** (`null` ids, `adminCidrs = [ "0.0.0.0/0" ]`, an empty admin list, a typo'd key). Expected: every command that needs the setting refuses and lists each problem, and nothing is applied. Tests: Task 1 (settings), Task 4 (module variables).
4. **The Azure token missing, expired, issued for the wrong tenant, or asked for a non-ARM resource.** Expected: the stand-in answers 400 with a message naming `task machines:token`, and the token command refuses a login for the wrong tenant. Tests: Task 2. Task 3 confirms that azurerm shows the stand-in's message.
5. **Deleting a machine whose Workspace is stuck or whose destroy fails.** Expected: the delete command exits non-zero, prints the Workspace's error, and names `task machines:unstick -- NAME` when it is the stuck-create case. Test: Task 10.

---

## Calls this plan makes

The spec leaves these to the builder. Listed so the owner can check them.

- **Token stand-in:** a sidecar in the provider pod listening on `127.0.0.1:8380`, so no other pod can reach it. This narrows the spec's "any pod can ask". It reads the token Secret through the Kubernetes API with the provider's own service account, so it needs no volumes. Crossplane's docs confirm sidecars and are silent on extra volumes.
- **Module source:** the private GitHub repo over HTTPS (the owner's decision), with the token stored as a git credentials file the provider reads. A release is a full commit id, taken from the flake's `self.rev`. A commit id cannot be moved to other content; a tag can.
- **Only pushed commits install.** `install` refuses a tree with uncommitted changes to tracked files, and a commit not yet on a branch of the GitHub repo.
- **GitHub token:** a fine-grained token that can only read the repo. The command reads it from a prompt, checks it against the GitHub API, and stores it in `machines/git-credentials`.
- **Names are checked at admission.** A `ValidatingAdmissionPolicy` checks the name and the namespace.
- **DNS:** the A record is an alias of the public IP (`target_resource_id`), as the old deployment does.
- **Expiry:** fixed at creation through `time_static`.
- **Settings shape:** DNS is one object, `{ zone, resourceGroup }`, so it cannot be half set. The repo is one setting, `moduleRepo`, an HTTPS GitHub address.
- **Destroy:** the Workspace passes `destroyArgs: ["-refresh=false"]`, so a destroy does not wait for an unreachable node. Trial 3 proves it.
- **Provider flags:** `--max-reconcile-rate` from settings (default 4), `--timeout=45m`, `--poll=30m`, plugin cache on.

## File Structure

| Path | Responsibility |
|---|---|
| `machines.nix` | The owner's settings. Nothing secret. |
| `tests/machines-settings.nix` | Valid sample settings for checks and tests. |
| `nix/crossplane.nix` | Settings validation, the settings JSON, the rendered manifests and the Crossplane chart. |
| `scripts/machines.sh` | `install`, `token`, `github-token`, `kubeconfig`, `delete` and `unstick`. |
| `scripts/azure-token-server.py` | The token stand-in, run as a sidecar. |
| `scripts/test-machines.sh` | `crossplane composition render` and `crossplane resource validate` on the manifests. Needs Docker. |
| `scripts/machines-e2e.sh` | The end-to-end run against the local VM with the stub root. |
| `scripts/management.sh` | plan, apply, destroy and env for the Azure management VM. |
| `modules/azure-talos-node/` | One machine: network, firewall, address, DNS, VM and the Talos module. Has tests. |
| `infra/machine/` | The root that Crossplane runs per machine. |
| `infra/management/` | The root for the management VM. |
| `tests/machine-stub/` | A root with no cloud resources, for the end-to-end run. |
| `tests/machines/` | A sample XR and an observed Workspace for `test-machines`. |
| `docs/research/2026-12-16-azure-trials.md` | Results of the Azure trials and the demo. |

### The `machines.sh` contract

The flake sets these variables. Every task that touches the script uses exactly these names.

| Variable | Meaning |
|---|---|
| `MACHINES_SETTINGS` | Path to the settings as JSON (nulls kept). |
| `MACHINES_SETTINGS_ERRORS` | Validation errors, one per line, each starting `<setting>: `. Empty when valid. |
| `MACHINES_RELEASE` | `self.rev`, the full 40-hex commit id. Empty when the tree has uncommitted changes. |
| `MACHINES_MANIFESTS` | Directory of rendered manifests. Empty when the settings are invalid or the release is empty. |
| `CROSSPLANE_CHART` | Path to the Crossplane Helm chart `.tgz`. |
| `MACHINES_TOKEN_NAMESPACE` | Namespace of the `azure-token` Secret. Default `crossplane-system`. |
| `MACHINES_SKIP_AZURE_CHECK` | `1`: `delete` skips listing Azure leftovers (used by the end-to-end run only). |
| `MACHINES_OUT` | Base directory for written kubeconfigs. Default `_out/machines`. |

Helpers in the script: `say`, `die`, `need_settings [KEY...]` (dies listing the errors for those keys, or for all keys when none are given, ending with "fix machines.nix"), `need_release` (dies with "commit your changes first: machines are built from commits"), and `setting KEY` (prints `jq -r` of the key).

### Names inside the cluster

- Crossplane, the provider and the `azure-token` Secret (key `token.json`, holding `{"access_token": "...", "expires_on": <epoch seconds>}`) are in `crossplane-system`.
- Everything else is in `machines`: the ProviderConfig `machines` (backend `kubernetes`, `secret_suffix = "machine"`), the GitHub credentials Secret `git-credentials` (key `.git-credentials`, one line `https://x-access-token:<token>@github.com`), Workspaces, state Secrets and kubeconfig Secrets.
- XRD `talosmachines.cluster.opendefence.fi`, Composition `talosmachines`. The composed resource is named `workspace` in the function input. DeploymentRuntimeConfig and Provider are both named `provider-opentofu`. The ValidatingAdmissionPolicy and its binding are both named `talosmachines.cluster.opendefence.fi`.
- Root outputs, in the module and both roots, and the keys in the Secret: `kubeconfig` and `talosconfig` (sensitive); `public_ip`, `dns_name` (`""` when DNS is off), `endpoint` and `expires`.
- XR status: `status.address`, `status.dnsName`, `status.expires`.

---

### Task 1: Settings and their validation

**Files:**
- Create: `machines.nix`, `tests/machines-settings.nix`, `nix/crossplane.nix`, `scripts/machines.sh`, `tests/test_machines.sh`
- Modify: `flake.nix` (imports, the `machines` app), `nix/checks.nix` (a `machines-settings` check, the format list), `Taskfile.yml`

**Interfaces:**
- Produces: `nix/crossplane.nix` as `{ pkgs, lib, versions }: { validate = settings: [ string ]; settingsJson = settings: derivation; }`. Task 8 adds `render` and `chart`. Also the `machines.sh` contract above, and the flake app `machines`.

`machines.nix` holds these keys, each with a one-line comment saying what it is and whether it may change while machines exist:

| Key | Committed value |
|---|---|
| `subscriptionId` | `null` |
| `tenantId` | `null` |
| `resourceGroup` | `null` |
| `imageId` | `null` |
| `adminCidrs` | `[ ]` |
| `dns` | `null`; the comment shows `{ zone = "solution.dev.pvarki.fi"; resourceGroup = "FDF-PVARKI-SOLUTION-static"; }` |
| `azureAccess` | `"workstation-token"` |
| `moduleRepo` | `null`; the comment shows `"https://github.com/<owner>/talos-azure-base.git"` |
| `maxReconcileRate` | `4` |

`tests/machines-settings.nix` uses subscription `00000000-0000-0000-0000-000000000001`, tenant `00000000-0000-0000-0000-000000000002`, resource group `rg-test`, image `/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Compute/images/talos-test-image`, admin networks `[ "198.51.100.0/24" ]`, DNS `{ zone = "example.test"; resourceGroup = "rg-dns"; }` and module repo `https://github.com/example/talos-azure-base.git`. The other keys are as committed.

- [ ] **Step 1: Write the failing evaluation checks** in `nix/checks.nix`. They are a second `expectations`-style set named `machines-settings`, built like `image-refs`. `errs = s: crossplane.validate (sample // s)` and `mentions = key: s: lib.any (lib.hasPrefix "${key}: ") (errs s)`:

```nix
"the sample settings are valid" = crossplane.validate sample == [ ];
"an unset subscription is reported" = mentions "subscriptionId" { subscriptionId = null; };
"a tenant that is not a GUID is reported" = mentions "tenantId" { tenantId = "contoso"; };
"an empty resource group is reported" = mentions "resourceGroup" { resourceGroup = ""; };
"an image that is not a resource id is reported" = mentions "imageId" { imageId = "talos"; };
"no admin network is reported" = mentions "adminCidrs" { adminCidrs = [ ]; };
"the whole internet is reported" = mentions "adminCidrs" { adminCidrs = [ "0.0.0.0/0" ]; };
"an address without a prefix is reported" = mentions "adminCidrs" { adminCidrs = [ "198.51.100.7" ]; };
"half-set DNS is reported" = mentions "dns" { dns = { zone = "example.test"; }; };
"an unbuilt access form is reported" = mentions "azureAccess" { azureAccess = "managed-identity"; };
"a module repo that is not a GitHub HTTPS address is reported" = mentions "moduleRepo" { moduleRepo = "git@github.com:example/talos-azure-base.git"; };
"zero workers is reported" = mentions "maxReconcileRate" { maxReconcileRate = 0; };
"an unknown setting is reported" = mentions "adminCidr" { adminCidr = [ ]; };
"the committed file has only known settings" =
  lib.all (e: !(lib.hasInfix "unknown setting" e)) (crossplane.validate (import ../machines.nix));
```

The unbuilt access form says "not built yet; see the design". `moduleRepo` must match `^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git$`. The unknown-key message is `<key>: unknown setting`. The whole-internet rule rejects `*`, `0.0.0.0/0`, `::/0`, `Internet`, `internet` and `any`, as the old deployment's variable validation does.

- [ ] **Step 2: Run it to make sure it fails**

Run: `nix flake check -L 2>&1 | tail -5`
Expected: evaluation error, because `nix/crossplane.nix` does not exist.

- [ ] **Step 3: Implement `validate` and `settingsJson` in `nix/crossplane.nix`.** `validate` returns `[ "<key>: <problem>" ]` and never throws. It uses `builtins.match` with `[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}` for ids and `([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}` for networks. `settingsJson` is `pkgs.writeText "machines-settings.json" (builtins.toJSON settings)`.

- [ ] **Step 4: Run it to make sure it passes**

Run: `nix flake check -L 2>&1 | grep -E 'machines-settings|error' ; echo done`
Expected: no error lines.

- [ ] **Step 5: Write the failing script tests** in `tests/test_machines.sh`, calling `bash scripts/machines.sh` with the contract variables set by hand:
  - No arguments: exits 2 and prints the usage text.
  - `frobnicate`: exits 2 with `unknown command [frobnicate]`.
  - `install` with `MACHINES_SETTINGS_ERRORS=$'subscriptionId: must be a subscription id\nadminCidrs: must not be empty'`: fails, and the output contains both lines and `fix machines.nix`.
  - `install` with valid settings but `MACHINES_RELEASE=`: fails with `commit your changes first`.

- [ ] **Step 6: Run it to make sure it fails**

Run: `bash -euo pipefail tests/test_machines.sh`
Expected: FAIL, because `scripts/machines.sh` does not exist.

- [ ] **Step 7: Implement the skeleton of `scripts/machines.sh`.** It has the usage header listing all six commands, the helpers from the contract, and the dispatch. `install` runs `need_settings` and `need_release`, then `die "not built yet"` until Task 9. In `flake.nix`, import `machinesSettings = import ./machines.nix`, `crossplane = import ./nix/crossplane.nix { inherit pkgs lib versions; }` and `release = self.rev or null`, and add the app `machines` with the runtime inputs `kubectl`, `kubernetes-helm`, `git`, `jq` and `coreutils`. It exports the contract variables (`MACHINES_MANIFESTS` and `CROSSPLANE_CHART` stay empty until Task 8) and runs `scripts/machines.sh`. Add `machines.nix` and `tests/machines-settings.nix` to the `format` check.

- [ ] **Step 8: Run the tests and make sure they pass**

Run: `bash -euo pipefail tests/test_machines.sh && nix flake check -L 2>&1 | tail -3`
Expected: no output from the test, and the flake check passes.

- [ ] **Step 9: Commit**

```bash
git add machines.nix tests/machines-settings.nix nix/crossplane.nix nix/checks.nix scripts/machines.sh tests/test_machines.sh flake.nix Taskfile.yml
git commit -m "feat(machines): settings file, its validation and the machines command"
```

---

### Task 2: The Azure token stand-in and the token command

**Files:**
- Create: `scripts/azure-token-server.py`, `tests/test_azure_token_server.sh`
- Modify: `scripts/machines.sh` (`token`), `tests/test_machines.sh`, `versions.json` (`token_server_image`), `tests/test_versions.sh`, `nix/checks.nix` (add `python3`, `curl` and `git` to the test inputs), `Taskfile.yml` (`machines:token`)

**Interfaces:**
- Consumes: the `machines.sh` contract (Task 1).
- Produces: the stand-in's environment, used by Tasks 3 and 8:

| Variable | Default |
|---|---|
| `TOKEN_LISTEN` | `127.0.0.1:8380` |
| `TOKEN_SECRET_NAMESPACE` | required |
| `TOKEN_SECRET_NAME` | `azure-token` |
| `KUBE_API` | `https://kubernetes.default.svc` |
| `KUBE_TOKEN_FILE` | `/var/run/secrets/kubernetes.io/serviceaccount/token` |
| `KUBE_CA_FILE` | `/var/run/secrets/kubernetes.io/serviceaccount/ca.crt` |
| `TOKEN_MIN_SECONDS` | `120` |

It also produces the command `machines.sh token [--once] [--every SECONDS]` (default every 120 s).

Stand-in behaviour. It answers any path. Every refusal is HTTP 400 with JSON `{"error": ..., "error_description": ...}`, never 5xx, because a 5xx makes Azure clients retry. It logs one line per request to stderr with the time, the resource and the outcome, never the token.

| Request | Answer |
|---|---|
| no `Metadata: true` header | `invalid_request`, "Required metadata header not specified" |
| `resource` missing, or not one of `https://management.azure.com`, `https://management.core.windows.net` (with or without a trailing `/`) | `invalid_resource`, "this stand-in serves only Azure Resource Manager tokens, not <resource>" |
| Secret absent, or no `token.json` key | `no_token`, "no Azure token in Secret <ns>/<name>: run `task machines:token` on the workstation" |
| `expires_on - now < TOKEN_MIN_SECONDS` | `token_expired`, "the Azure token in Secret <ns>/<name> expires at <ISO UTC>: run `task machines:token` on the workstation" |
| otherwise | 200, IMDS form: `access_token`, `client_id` `""`, and the strings `expires_in`, `expires_on`, `ext_expires_in` and `not_before`, plus `resource` (as asked) and `token_type` `"Bearer"` |

- [ ] **Step 1: Write the failing stand-in test** in `tests/test_azure_token_server.sh`. It serves a fake Kubernetes API with `python3 -m http.server --directory "$T/api" PORT`, so the file `$T/api/api/v1/namespaces/ns/secrets/azure-token` plays the Secret. It starts the stand-in on another free port with `KUBE_API=http://127.0.0.1:APIPORT`, `TOKEN_SECRET_NAMESPACE=ns` and a temporary `KUBE_TOKEN_FILE`, and waits for both ports. Each check is a `curl -s -w '%{http_code}'` and asserts the code and the `.error` field with `jq`:
  - A valid Secret (token `SECRET-TOKEN-0123`, expiring in 3600 s) with the header and `resource=https://management.azure.com/`: 200, `.access_token == "SECRET-TOKEN-0123"`, `.token_type == "Bearer"`, `.resource` echoed, `(.expires_in|tonumber) > 3000`.
  - The same without the header: 400 `invalid_request`.
  - `resource=https://graph.microsoft.com/`: 400 `invalid_resource`.
  - No `resource`: 400 `invalid_resource`.
  - The Secret file removed: 400 `no_token`, and the description contains `task machines:token`.
  - `expires_on` in 60 s: 400 `token_expired`.
  - The stand-in's stderr log does not contain `SECRET-TOKEN-0123`.

- [ ] **Step 2: Run it to make sure it fails**

Run: `bash -euo pipefail tests/test_azure_token_server.sh`
Expected: FAIL, because the stand-in does not exist.

- [ ] **Step 3: Implement `scripts/azure-token-server.py`** with `http.server.ThreadingHTTPServer` and `urllib.request`, standard library only, so the same file runs in the cluster image. It reads the Secret on every request: `GET {KUBE_API}/api/v1/namespaces/{ns}/secrets/{name}` with a bearer token from `KUBE_TOKEN_FILE`, and with an SSL context from `KUBE_CA_FILE` only when `KUBE_API` is https. A 404 there means `no_token`.

- [ ] **Step 4: Run it to make sure it passes**

Run: `bash -euo pipefail tests/test_azure_token_server.sh`
Expected: no output, exit 0.

- [ ] **Step 5: Write the failing token-command tests** in `tests/test_machines.sh`. The `az` stub answers `account show` with `{"tenantId": TENANT, "id": SUB}`, `account get-access-token ... --output json` with a JSON whose `accessToken` is `SECRET-TOKEN-0123` and whose `expires_on` is now plus 3600, and `--query expires_on --output tsv` with that number. Each stub logs its argv. The `kubectl` stub also saves its stdin. Assertions for `token --once`:
  - It exits 0.
  - The combined output, the `az` argv log and the `kubectl` argv log contain no `SECRET-TOKEN-0123`.
  - `kubectl` was called with `apply --server-side --field-manager=machines-token`.
  - The saved stdin is a Secret `crossplane-system/azure-token` whose `.data["token.json"] | @base64d | fromjson` has `.access_token == "SECRET-TOKEN-0123"` and a numeric `.expires_on`.
  - With `MACHINES_TOKEN_NAMESPACE=trial`, the Secret's namespace is `trial`.
  - With `az account show` returning another tenant, it exits 1, the output contains `tenant`, and `kubectl` was never called.
  - With `MACHINES_SETTINGS_ERRORS='tenantId: must be a tenant id'`, it refuses. With only `imageId: ...` in the errors, it still runs, because `token` calls `need_settings tenantId subscriptionId`.

- [ ] **Step 6: Run it to make sure it fails**

Run: `bash -euo pipefail tests/test_machines.sh`
Expected: FAIL on the first `token` assertion.

- [ ] **Step 7: Implement `token` in `scripts/machines.sh`.** Check `az account show` against `tenantId`. Then, once or every `--every` seconds:

```bash
az account get-access-token --resource https://management.azure.com/ --tenant "$tenant" --output json |
  jq -c --arg ns "$ns" '{apiVersion: "v1", kind: "Secret", type: "Opaque",
    metadata: {name: "azure-token", namespace: $ns},
    data: {"token.json": ({access_token: .accessToken, expires_on: .expires_on} | tojson | @base64)}}' |
  kubectl apply --server-side --field-manager=machines-token --force-conflicts -f - >/dev/null
```

Report the expiry from a second call, `az account get-access-token --resource https://management.azure.com/ --tenant "$tenant" --query expires_on --output tsv`. Stop with a message naming `az login` when `az` fails. Pin `token_server_image` in `versions.json` to the newest `docker.io/library/python:3.14-alpine…` tag, by digest (`crane digest`), and add a test in `tests/test_versions.sh` that it contains `@sha256:`.

- [ ] **Step 8: Run all checks and make sure they pass**

Run: `nix flake check -L 2>&1 | tail -3`
Expected: pass.

- [ ] **Step 9: Commit**

```bash
git add scripts/azure-token-server.py tests/test_azure_token_server.sh scripts/machines.sh tests/test_machines.sh versions.json tests/test_versions.sh nix/checks.nix Taskfile.yml
git commit -m "feat(machines): Azure token stand-in and the command that feeds it"
```

---

### Task 3: Trial 1 in Azure, with the owner: azurerm through the stand-in

This proves the demo form of Azure access before anything is built on it. Throwaway files go in `_out/trials/`. **Stop condition:** if run (c) fails, stop the plan and bring the full error to the owner, because the spec's Azure access route is then wrong.

**Files:**
- Create: `docs/research/2026-12-16-azure-trials.md` (results; the later trials append)

- [ ] **Step 1: Prepare.** The owner runs `az login` and fills `subscriptionId`, `tenantId` and `resourceGroup` in `machines.nix`. Then `nix run .#vm -- up` and `eval "$(nix run .#vm -- env)"`.

- [ ] **Step 2: Write `_out/trials/trial1.yaml`** with these objects:
  - Namespace `trial`.
  - ServiceAccount `trial`.
  - A Role allowing `get` on the Secret `azure-token`, and a RoleBinding to the ServiceAccount.
  - A ConfigMap `stand-in`, made with `kubectl -n trial create configmap stand-in --from-file=scripts/azure-token-server.py --dry-run=client -o yaml`.
  - A Pod `trial` with `serviceAccountName: trial` and two containers. `azure-token` runs `versions.token_server_image` with `python3 /stand-in/azure-token-server.py`, `TOKEN_SECRET_NAMESPACE=trial` and the ConfigMap mounted at `/stand-in`. `tofu` runs `ghcr.io/opentofu/opentofu:1.13.10` (or the newest 1.13 tag from `crane ls ghcr.io/opentofu/opentofu`) with command `sleep 3600` and env `ARM_USE_MSI=true`, `ARM_USE_CLI=false`, `ARM_MSI_ENDPOINT=http://127.0.0.1:8380/metadata/identity/oauth2/token`, `ARM_SUBSCRIPTION_ID` and `ARM_TENANT_ID`.

  Copy in a `main.tf` that requires `hashicorp/azurerm ~> 5.16`, has `provider "azurerm" { features {} }`, reads `data "azurerm_resource_group" "this"` with the owner's group, and outputs its `location`.

- [ ] **Step 3: Run (a), no token.** `kubectl -n trial exec trial -c tofu -- sh -c 'cd /work && tofu init -input=false >/dev/null && tofu apply -auto-approve -input=false'`
Expected: fails, and the error shown contains `no Azure token in Secret trial/azure-token` and `task machines:token`. Record the exact text the user sees.

- [ ] **Step 4: Run (b), expired token.** `kubectl -n trial create secret generic azure-token --from-literal=token.json='{"access_token":"x","expires_on":1}'`, run the same command, then delete the Secret.
Expected: fails with `expires at`. Record the text.

- [ ] **Step 5: Run (c), the owner's token.** `MACHINES_TOKEN_NAMESPACE=trial nix run .#machines -- token --once`, then run the same command.
Expected: `Apply complete!` and `location = "<the group's region>"`.

- [ ] **Step 6: Record and clean up.** Write the three results, the azurerm version and the date to `docs/research/2026-12-16-azure-trials.md`. Then `kubectl delete namespace trial`.

- [ ] **Step 7: Commit**

```bash
git add docs/research/2026-12-16-azure-trials.md machines.nix
git commit -m "docs: trial 1, azurerm authenticates through the token stand-in"
```

Commit `machines.nix` only if the owner agrees to keep their ids in the private repo. Otherwise leave it unstaged.

---

### Task 4: The machine module

**Files:**
- Create: `modules/azure-talos-node/{main.tf,variables.tf,outputs.tf,versions.tf,.terraform.lock.hcl}`, `modules/azure-talos-node/tests/node.tftest.hcl`
- Modify: `scripts/test-tf.sh` (validate and test the new module)

**Interfaces:**
- Produces the module inputs `name`, `resource_group_name`, `image_id`, `admin_cidrs` (`list(string)`), `vm_size` (`"Standard_D4ads_v5"`), `os_disk_size_gb` (`128`), `expires` (`string`, `null`), `dns` (`object({ zone = string, resource_group = string })`, `null`), `public_ports` (`bool`, `true`), `wildcard_dns` (`bool`, `true`) and `identity_id` (`string`, `null`). Outputs are as in "Names inside the cluster". Resource addresses used by the tests: `time_static.created`, `data.azurerm_resource_group.this`, `azurerm_virtual_network.this`, `azurerm_subnet.this`, `azurerm_network_security_group.this`, `azurerm_network_security_rule.{subnet,admin,public}`, `azurerm_public_ip.this`, `azurerm_network_interface.this`, `azurerm_network_interface_security_group_association.this`, `azurerm_dns_a_record.this` (count), `azurerm_dns_cname_record.wildcard` (count), `tls_private_key.unused`, `azurerm_linux_virtual_machine.this` and `module.talos`.

Shape, from the spec and `examples/azure-vm/main.tf`:
- **Network:** location from the resource group data source. VNet `10.0.0.0/16`, subnet `10.0.1.0/24`, static private IP `cidrhost(subnet, 10)`.
- **Firewall:** a `subnet` rule (300, Tcp, from the subnet to the subnet), `admin` rules (`kubernetes_api` 501 on 6443 and `talos_api` 502 on 50000, from `admin_cidrs`), and `public` rules from the old deployment's table (names and priorities as in `../terraform-k8s-deployment/vnet.tf`), created only when `public_ports`.
- **DNS:** the A record (alias of the public IP, TTL 300) is created when `dns != null`. The CNAME `*.<name>` → `<name>.<zone>` is created when `dns != null && wildcard_dns`.
- **VM:**
  - Built from `image_id`, OS disk `<name>-os`, Premium_LRS, `custom_data = module.talos.custom_data`, `boot_diagnostics {}`, no VM agent, a dynamic `identity` block of type `UserAssigned` when `identity_id` is set.
  - `lifecycle { ignore_changes = [custom_data, source_image_id] }`.
  - `depends_on` the NSG association and the A record.
- **Talos:** `module "talos" { source = "../talos-single-node" }`. Endpoint `https://<name>.<zone>:6443` with DNS, otherwise `https://<public ip>:6443`. `node` is the public IP. `cert_sans` are the public IP and the DNS name when there is one.
- **Expiry:** `coalesce(var.expires, formatdate("YYYY-MM-DD", timeadd(time_static.created.rfc3339, "2190h")))`.
- **Variable validation:** the name regex from the Global Constraints. Admin networks must not be empty and must not be any of `*`, `0.0.0.0/0`, `::/0`, `Internet`, `internet` or `any`. Expiry must match `^[0-9]{4}-[0-9]{2}-[0-9]{2}$`.

- [ ] **Step 1: Write the failing test** in `modules/azure-talos-node/tests/node.tftest.hcl`:

```hcl
mock_provider "azurerm" {
  mock_data "azurerm_resource_group" {
    defaults = { location = "northeurope" }
  }
}
mock_provider "tls" {}

override_resource {
  target = azurerm_public_ip.this
  values = { ip_address = "203.0.113.10" }
}

override_module {
  target  = module.talos
  outputs = { custom_data = "Y3VzdG9tLWRhdGE=", kubeconfig = "kubeconfig-stub", talosconfig = "talosconfig-stub" }
}

variables {
  name                = "otter"
  resource_group_name = "rg-test"
  image_id            = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Compute/images/talos-a"
  admin_cidrs         = ["198.51.100.0/24"]
  dns                 = { zone = "example.test", resource_group = "rg-dns" }
}

run "names_derive_from_the_machine_name" {
  assert {
    condition = [azurerm_virtual_network.this.name, azurerm_subnet.this.name, azurerm_network_security_group.this.name,
      azurerm_public_ip.this.name, azurerm_network_interface.this.name, azurerm_linux_virtual_machine.this.name,
      azurerm_linux_virtual_machine.this.os_disk[0].name] == ["otter-vnet", "otter-snet", "otter-nsg", "otter-pip", "otter-nic", "otter", "otter-os"]
    error_message = "names must follow the old deployment's suffixes"
  }
  assert {
    condition     = alltrue([for rg in [azurerm_virtual_network.this.resource_group_name, azurerm_linux_virtual_machine.this.resource_group_name] : rg == "rg-test"]) && azurerm_linux_virtual_machine.this.location == "northeurope"
    error_message = "everything goes into the given group, in its region"
  }
  assert {
    condition     = azurerm_dns_a_record.this[0].name == "otter" && azurerm_dns_a_record.this[0].resource_group_name == "rg-dns" && azurerm_dns_cname_record.wildcard[0].name == "*.otter" && azurerm_dns_cname_record.wildcard[0].record == "otter.example.test"
    error_message = "one A record and one wildcard CNAME"
  }
  assert {
    condition     = output.endpoint == "https://otter.example.test:6443" && output.dns_name == "otter.example.test" && output.public_ip == "203.0.113.10"
    error_message = "the API endpoint is the DNS name when DNS is on"
  }
}

run "firewall_matches_the_old_deployment" {
  assert {
    condition = { for k, r in azurerm_network_security_rule.public : k => "${r.priority} ${r.protocol} ${join(",", sort(tolist(r.destination_port_ranges)))} ${r.source_address_prefix}" } == {
      traefik_http   = "1000 Tcp 80 *"
      traefik_https  = "1001 Tcp 443 *"
      keycloak       = "1002 Tcp 9443 *"
      tak            = "1010 Tcp 8089,8090-8094,8443,9000-9002 *"
      matrix_rtc_tcp = "1020 Tcp 5349,7881 *"
      matrix_rtc_udp = "1021 Udp 3478,7882 *"
      mediamtx_tcp   = "1030 Tcp 1936,8322,8890,9888,9889,9996,9997 *"
      mediamtx_udp   = "1031 Udp 8890 *"
      mumble         = "1040 Tcp 64738 *"
    }
    error_message = "public rules must match the spec's table"
  }
  assert {
    condition = { for k, r in azurerm_network_security_rule.admin : k => "${r.priority} ${r.protocol} ${join(",", tolist(r.destination_port_ranges))} ${join(",", sort(tolist(r.source_address_prefixes)))}" } == {
      kubernetes_api = "501 Tcp 6443 198.51.100.0/24"
      talos_api      = "502 Tcp 50000 198.51.100.0/24"
    }
    error_message = "6443 and 50000 are open to the admin networks only"
  }
  assert {
    condition     = alltrue([for r in concat(values(azurerm_network_security_rule.public), values(azurerm_network_security_rule.admin)) : !contains(r.destination_port_ranges, "22")])
    error_message = "no rule for SSH"
  }
}

run "every_resource_carries_the_tags" {
  assert {
    condition = alltrue([for t in [azurerm_virtual_network.this.tags, azurerm_network_security_group.this.tags, azurerm_public_ip.this.tags,
      azurerm_network_interface.this.tags, azurerm_linux_virtual_machine.this.tags, azurerm_dns_a_record.this[0].tags,
    azurerm_dns_cname_record.wildcard[0].tags] : t["talos-machine"] == "otter" && t["backup"] == "nobackup" && can(regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", t["fi.fdf.pilvi.expires"]))])
    error_message = "machine-name, backup and expiry tags on every resource"
  }
}

run "expiry_defaults_to_three_months_after_creation" {
  assert {
    condition     = output.expires == formatdate("YYYY-MM-DD", timeadd(time_static.created.rfc3339, "2190h"))
    error_message = "2190h after creation"
  }
}

run "expiry_is_fixed_at_creation" {
  command = plan
  assert {
    condition     = output.expires == run.expiry_defaults_to_three_months_after_creation.expires
    error_message = "a second plan must not move the expiry"
  }
}

run "a_new_image_does_not_touch_the_vm" {
  command   = plan
  variables { image_id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Compute/images/talos-b" }
  assert {
    condition     = endswith(azurerm_linux_virtual_machine.this.source_image_id, "/talos-a")
    error_message = "the image id is ignored after creation"
  }
}

run "a_given_expiry_is_used" {
  command   = plan
  variables { expires = "2027-01-31" }
  assert {
    condition     = output.expires == "2027-01-31"
    error_message = "expires overrides the default"
  }
}

run "dns_off_makes_no_records" {
  command   = plan
  variables { dns = null }
  assert {
    condition     = length(azurerm_dns_a_record.this) == 0 && length(azurerm_dns_cname_record.wildcard) == 0 && output.endpoint == "https://203.0.113.10:6443" && output.dns_name == ""
    error_message = "no records and an address endpoint without DNS"
  }
}

run "management_shape" {
  command   = plan
  variables {
    public_ports = false
    wildcard_dns = false
    identity_id  = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.ManagedIdentity/userAssignedIdentities/mgmt"
  }
  assert {
    condition     = length(azurerm_network_security_rule.public) == 0 && length(azurerm_dns_cname_record.wildcard) == 0 && length(azurerm_dns_a_record.this) == 1 && azurerm_linux_virtual_machine.this.identity[0].type == "UserAssigned"
    error_message = "no public ports, no wildcard, identity attached"
  }
}

run "forty_characters_are_accepted" {
  command   = plan
  variables { name = "abcdefghijabcdefghijabcdefghijabcdefghij" }
}

run "forty_one_characters_are_refused" {
  command         = plan
  variables { name = "abcdefghijabcdefghijabcdefghijabcdefghijk" }
  expect_failures = [var.name]
}

run "a_dot_is_refused" {
  command         = plan
  variables { name = "ot.ter" }
  expect_failures = [var.name]
}

run "a_leading_digit_is_refused" {
  command         = plan
  variables { name = "9lives" }
  expect_failures = [var.name]
}

run "the_whole_internet_is_refused" {
  command         = plan
  variables { admin_cidrs = ["0.0.0.0/0"] }
  expect_failures = [var.admin_cidrs]
}

run "no_admin_network_is_refused" {
  command         = plan
  variables { admin_cidrs = [] }
  expect_failures = [var.admin_cidrs]
}

run "a_bad_expiry_is_refused" {
  command         = plan
  variables { expires = "31.1.2027" }
  expect_failures = [var.expires]
}
```

- [ ] **Step 2: Run it to make sure it fails**

Run: `tofu -chdir=modules/azure-talos-node init -backend=false >/dev/null; tofu -chdir=modules/azure-talos-node test`
Expected: FAIL, because the configuration has no resources yet.

- [ ] **Step 3: Implement the module** as described above. Build the lock file for `azurerm`, `tls`, `time` and `talos` with both registries, as in the Global Constraints. In `scripts/test-tf.sh`, add `modules/azure-talos-node` to `roots` and run `test` for both tested modules.

- [ ] **Step 4: Run the tests and make sure they pass**

Run: `nix run .#test-tf`
Expected: for both `== terraform` and `== tofu`, `Success!` for every validate, and `Success! N passed, 0 failed.` for both modules.

- [ ] **Step 5: Commit**

```bash
git add modules/azure-talos-node scripts/test-tf.sh
git commit -m "feat(module): one Talos machine in an existing resource group"
```

---

### Task 5: The machine root

**Files:**
- Create: `infra/machine/{main.tf,variables.tf,outputs.tf,versions.tf,.terraform.lock.hcl}`, `tests/test_no_new_groups.sh`
- Modify: `scripts/test-tf.sh` (validate `infra/machine`), `nix/checks.nix` (add `../modules/azure-talos-node` and `../infra` to `testSource`)

**Interfaces:**
- Consumes: the module from Task 4.
- Produces: the root inputs `name`, `resource_group_name`, `image_id`, `admin_cidrs`, `vm_size`, `os_disk_size_gb`, `expires` and `dns` (the same types as the module; `dns` keys `zone` and `resource_group`). These are the `varmap` keys Task 8 renders. Outputs are as in "Names inside the cluster".

The root holds `provider "azurerm" { features {} }` and no backend block. The provider configuration injects the backend in the cluster, and the state stays local for the trials.

- [ ] **Step 1: Write the failing test** `tests/test_no_new_groups.sh`. It greps `modules/azure-talos-node`, `infra/machine` and (once it exists) `infra/management` for `resource "azurerm_resource_group"`, `resource "azurerm_user_assigned_identity"` and `resource "azurerm_role_assignment"`, and fails on any match. It also asserts that `infra/machine/variables.tf` declares exactly the eight inputs above (`grep -c '^variable '` is 8).

- [ ] **Step 2: Run it to make sure it fails**

Run: `bash -euo pipefail tests/test_no_new_groups.sh`
Expected: FAIL, because `infra/machine/variables.tf` is missing.

- [ ] **Step 3: Implement `infra/machine`.** It passes everything through to `module "node" { source = "../../modules/azure-talos-node" }` and re-exports the six outputs. Build the lock file with both registries. Add the root to `roots` in `scripts/test-tf.sh`.

- [ ] **Step 4: Run the tests and make sure they pass**

Run: `bash -euo pipefail tests/test_no_new_groups.sh && nix run .#test-tf && nix flake check -L 2>&1 | tail -2`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add infra/machine tests/test_no_new_groups.sh scripts/test-tf.sh nix/checks.nix
git commit -m "feat(infra): the machine root Crossplane runs per machine"
```

---

### Task 6: Trials 2 and 3 in Azure, with the owner: the real root, by hand

**Stop condition:** if the second plan is not empty, or the destroy of a stopped VM does not complete, stop and fix the module before any Crossplane work. The spec treats both as musts. Fixes go into Task 4's module, with a test where one is possible.

**Files:**
- Modify: `docs/research/2026-12-16-azure-trials.md`, and the module if a stop condition fires

- [ ] **Step 1: Prepare.** The owner has a managed image (the one `nix run .#azure-test -- up` makes is `talos-test-image`) and fills `imageId`, `adminCidrs` (their workstation address `/32`) and, if their login can write the zone, `dns` in `machines.nix`. Write `_out/trials/machine.tfvars.json` with name `trial-otter` and the matching inputs. Then `export ARM_SUBSCRIPTION_ID=…` and `tofu -chdir=infra/machine init -input=false`.

- [ ] **Step 2: Create.** `time tofu -chdir=infra/machine apply -auto-approve -var-file=$PWD/_out/trials/machine.tfvars.json -state=$PWD/_out/trials/machine.tfstate`
Expected: `Apply complete!`. Record the minutes.

- [ ] **Step 3: Check that the second plan is empty, twice, five minutes apart.** Run `tofu -chdir=infra/machine plan -detailed-exitcode -var-file=… -state=…; echo $?`
Expected: `0` both times.

- [ ] **Step 4: Check the cluster.**
  - Write `tofu … output -raw kubeconfig` to `_out/trials/kubeconfig` (mode 600). `kubectl --kubeconfig _out/trials/kubeconfig get nodes` shows `Ready`, and its server is `https://trial-otter.<zone>:6443` when DNS is on.
  - `tofu … state pull | gzip -c | wc -c` is under 1048576. Record it.
  - `talosctl -n <ip> read /proc/cpuinfo | grep -cwE 'vmx|svm'` is above 0 (nested virtualization on `Standard_D4ads_v5`).
  - With DNS on, `dig +short` of `trial-otter`, `tak.trial-otter`, `mtls.tak.trial-otter` and `sandbox.cryptpad.trial-otter` under the zone all give the address.
  - `timeout 6 bash -c '</dev/tcp/<ip>/443'` fails at once with "Connection refused", not by timing out: the port is open and nothing listens yet.

  Record each result.

- [ ] **Step 5: Trial 3, the stopped VM.** `az vm deallocate -g <rg> -n trial-otter`. Then `time tofu … plan -detailed-exitcode`, and record how long it blocks and what it says. Then `time tofu … destroy -refresh=false -auto-approve`.
Expected: `Destroy complete!`, and `az resource list -g <rg> --query "[?tags.\"talos-machine\"=='trial-otter' || name=='trial-otter-os'].name" -o tsv` prints nothing. With DNS, `az network dns record-set list -g <zone rg> -z <zone> --query "[?name=='trial-otter' || name=='*.trial-otter'].name" -o tsv` prints nothing too.

- [ ] **Step 6: Clean up and record.** `git checkout infra/machine/.terraform.lock.hcl` (init rewrites it). Delete `_out/trials/machine.tfstate*` and the kubeconfig. Append results 2 and 3 to the trial notes, with the minutes, the state size, nested virtualization, DNS and the stall time.

- [ ] **Step 7: Commit**

```bash
git add docs/research/2026-12-16-azure-trials.md
git commit -m "docs: trials 2 and 3, the machine root in Azure"
```

---

### Task 7: The GitHub token command

**Files:**
- Modify: `scripts/machines.sh` (`github-token`), `tests/test_machines.sh`, `Taskfile.yml` (`machines:github-token`)

**Interfaces:**
- Consumes: the `machines.sh` contract (Task 1), the `moduleRepo` setting.
- Produces: `machines.sh github-token`, which writes Secret `machines/git-credentials` with key `.git-credentials`. Task 8's ProviderConfig reads it.

Behaviour:
1. `need_settings moduleRepo`.
2. Die with "run task machines:install first" when namespace `machines` does not exist.
3. Read the token: with a terminal, prompt "Paste a read-only GitHub token for <owner>/<repo>:" and read it with `read -rs`; otherwise read one line from stdin. Refuse an empty token.
4. Check it: `printf 'Authorization: Bearer %s\n' "$token" | curl -s -o /dev/null -w '%{http_code}' -H @- https://api.github.com/repos/<owner>/<repo>`. Anything but `200` dies with "the token cannot read <owner>/<repo> (HTTP <code>)".
5. Store it: `printf '%s' "$token" | jq -Rc '{apiVersion: "v1", kind: "Secret", type: "Opaque", metadata: {name: "git-credentials", namespace: "machines"}, data: {".git-credentials": ("https://x-access-token:" + . + "@github.com\n" | @base64)}}' | kubectl apply --server-side --field-manager=machines-github-token --force-conflicts -f - >/dev/null`.
6. Say "stored; machines can fetch <owner>/<repo>". `printf` is a shell builtin, so the token never appears in a process argument.

- [ ] **Step 1: Write the failing tests** in `tests/test_machines.sh`. The token `ghp-TEST-0123` comes in on stdin. The `curl` stub logs its argv, saves its stdin and prints the code in `$CURL_CODE`. The `kubectl` stub logs its argv, saves its stdin, and answers `get namespace machines` according to `$NS_EXISTS`.
  - With code `200`, it exits 0. The saved Secret's `.data[".git-credentials"] | @base64d` equals `https://x-access-token:ghp-TEST-0123@github.com` plus a newline. `ghp-TEST-0123` appears in no argv log and not in the command's output. `curl` was called with `https://api.github.com/repos/example/talos-azure-base`.
  - With code `404`, it exits 1 with `cannot read example/talos-azure-base`, and `kubectl apply` was never called.
  - With empty input, it exits 1 with `empty`.
  - Without the namespace, it exits 1 with `task machines:install`.

- [ ] **Step 2: Run them to make sure they fail**

Run: `bash -euo pipefail tests/test_machines.sh`
Expected: FAIL at the first `github-token` assertion.

- [ ] **Step 3: Implement `github-token`** as described above.

- [ ] **Step 4: Run them to make sure they pass**

Run: `bash -euo pipefail tests/test_machines.sh && nix flake check -L 2>&1 | tail -2`
Expected: pass.

- [ ] **Step 5: Commit**

```bash
git add scripts/machines.sh tests/test_machines.sh Taskfile.yml
git commit -m "feat(machines): store a read-only GitHub token for the module source"
```

---

### Task 8: The Crossplane manifests

**Files:**
- Modify: `nix/crossplane.nix` (`render`, `chart`), `flake.nix` (`MACHINES_MANIFESTS`, `CROSSPLANE_CHART`, the `test-machines` app), `nix/checks.nix` (`MACHINES_TEST_MANIFESTS` and `yq-go` for the tests), `versions.json`, `tests/test_versions.sh`, `Taskfile.yml` (`test:machines`)
- Create: `tests/test_crossplane_manifests.sh`, `scripts/test-machines.sh`, `tests/machines/xr.yaml`, `tests/machines/observed.yaml`

**Interfaces:**
- Consumes: `validate` (Task 1), the stand-in's environment (Task 2), the Secret `git-credentials` (Task 7), the root inputs (Task 5).
- Produces: `render = { settings, release, machineRoot ? "infra/machine" }: derivation` and `chart`, a `pkgs.fetchurl` of `https://charts.crossplane.io/stable/crossplane-${versions.crossplane}.tgz` with its hash.

  `render` writes one object per file, as YAML via `pkgs.formats.yaml`:

  | Directory | Files |
  |---|---|
  | `10-packages/` | `function-patch-and-transform.yaml`, `function-auto-ready.yaml`, `runtime-config.yaml`, `provider.yaml` |
  | `20-base/` | `namespace.yaml` |
  | `30-api/` | `provider-config.yaml`, `xrd.yaml`, `composition.yaml`, `policy.yaml`, `policy-binding.yaml` |

  The flake renders the real manifests only when `validate machinesSettings == [ ]` and `release != null`. The test manifests use `tests/machines-settings.nix` and release `0123456789abcdef0123456789abcdef01234567`.

What each object must hold:
- **Packages:** `xpkg.crossplane.io/crossplane-contrib/function-patch-and-transform:${versions.function_patch_and_transform}`, the same form for `function-auto-ready`, and `xpkg.upbound.io/upbound/provider-opentofu:${versions.provider_opentofu}` with `runtimeConfigRef.name: provider-opentofu`.
- **DeploymentRuntimeConfig:**
  - Container `package-runtime`: args `--max-reconcile-rate=<maxReconcileRate>`, `--timeout=45m` and `--poll=30m`. Env `ARM_USE_MSI=true`, `ARM_USE_CLI=false`, `ARM_MSI_ENDPOINT=http://127.0.0.1:8380/metadata/identity/oauth2/token`, and `ARM_SUBSCRIPTION_ID` and `ARM_TENANT_ID` from settings.
  - Container `azure-token`: image `versions.token_server_image`, command `python3 -c <contents of scripts/azure-token-server.py>`, env `TOKEN_SECRET_NAMESPACE` from `fieldRef: metadata.namespace`. No volumes.
- **ProviderConfig `machines`** (kind `ProviderConfig`, namespace `machines`): `pluginCache: true`, `credentials: [{ filename: ".git-credentials", source: Secret, secretRef: { namespace: machines, name: git-credentials, key: ".git-credentials" } }]` (exactly that filename; the provider's git reads it), and `configuration` holding only `terraform { backend "kubernetes" { secret_suffix = "machine"  namespace = "machines"  in_cluster_config = true } }`.
- **XRD:**
  - `apiextensions.crossplane.io/v2`, `scope: Namespaced`, version `v1alpha1` served and referenceable.
  - Fields `spec.vmSize` (default `Standard_D4ads_v5`), `spec.diskSizeGb` (integer, 30 to 4095, default 128), `spec.expires` (pattern `^[0-9]{4}-[0-9]{2}-[0-9]{2}$`) and `spec.release` (pattern `^[0-9a-f]{40}$`, default the release).
  - Each of these four fields carries `x-kubernetes-validations: [{ rule: "self == oldSelf", message: "<field> cannot change after creation; delete the machine and create a new one" }]`. `spec` carries `has(self.expires) == has(oldSelf.expires)` with the same message for `expires`.
  - Status fields `address`, `dnsName` and `expires`.
  - Printer columns `ADDRESS` (`.status.address`), `DNS` (`.status.dnsName`), `EXPIRES` (`.status.expires`) and `RELEASE` (`.spec.release`).
- **Composition `talosmachines`:**
  - `mode: Pipeline`: a step `workspace` (function-patch-and-transform, `pt.fn.crossplane.io/v1beta1` `Resources`), then a step `ready` (function-auto-ready).
  - The base Workspace (`opentofu.m.upbound.io/v1beta1`) has `providerConfigRef: { kind: ProviderConfig, name: machines }` and `forProvider` with `source: Remote`, `entrypoint: <machineRoot>`, `remotePullPolicy: IfNotPresent`, `destroyArgs: ["-refresh=false"]` and `enableTofuCLILogging: true`.
  - Its `varmap` holds `resource_group_name`, `image_id`, `admin_cidrs`, and `dns: { zone, resource_group }` only when DNS is set.
  - Patches:
    - `spec.release` → `spec.forProvider.module`, with the Format transform `git::<moduleRepo>?ref=%s`.
    - `metadata.name` → `varmap.name`.
    - `spec.vmSize` → `varmap.vm_size`.
    - `spec.diskSizeGb` → `varmap.os_disk_size_gb`.
    - `spec.expires` → `varmap.expires`.
    - `metadata.name` → `spec.writeConnectionSecretToRef.name`, with the Format transform `%s-kubeconfig`.
    - `ToCompositeFieldPath` from `status.atProvider.outputs.{public_ip,dns_name,expires}` to `status.{address,dnsName,expires}`.
- **ValidatingAdmissionPolicy** on `CREATE` of `talosmachines` in `cluster.opendefence.fi`, with `failurePolicy: Fail` and two validations:
  - `object.metadata.name.matches('^[a-z]([a-z0-9-]{0,38}[a-z0-9])?$')`, with the message "a machine name is 1 to 40 lowercase letters, digits and hyphens, starts with a letter and does not end with a hyphen".
  - `object.metadata.namespace == 'machines'`, with the message "machines live in the machines namespace".

  The binding uses `validationActions: [Deny]`.

- [ ] **Step 1: Write the failing manifest test** `tests/test_crossplane_manifests.sh`, run on `$MACHINES_TEST_MANIFESTS` with `yq`. Assert every value in the list above that comes from settings, `versions.json` or the spec: package references, the env values, both container names and images, the XRD group, kind, scope and the three defaults, the five `self == oldSelf`-style rules, the Format string `git::https://github.com/example/talos-azure-base.git?ref=%s`, `entrypoint`, `destroyArgs`, `remotePullPolicy`, `providerConfigRef`, `varmap.resource_group_name == "rg-test"`, `varmap.dns.zone == "example.test"`, the backend block, the `.git-credentials` credentials entry, `provider "azurerm"` absent from the ProviderConfig, both policy expressions, and that `20-base` holds only the namespace.

- [ ] **Step 2: Run it to make sure it fails**

Run: `nix flake check -L 2>&1 | grep -E 'FAIL|error' | head`
Expected: `FAIL tests/test_crossplane_manifests.sh`.

- [ ] **Step 3: Implement `render` and `chart`,** pin the four Crossplane versions in `versions.json` (and test them in `tests/test_versions.sh`), and wire `MACHINES_MANIFESTS`, `CROSSPLANE_CHART` and `MACHINES_TEST_MANIFESTS` in the flake. Get the chart hash with `nix store prefetch-file`.

- [ ] **Step 4: Run it to make sure it passes**

Run: `nix flake check -L 2>&1 | tail -2`
Expected: pass.

- [ ] **Step 5: Write the render-and-validate test** `scripts/test-machines.sh`. The flake app `test-machines` runs it with `crossplane-cli`, `yq-go` and `jq`; Docker comes from the environment, and the script dies with "needs a running Docker" when `docker info` fails. It uses `tests/machines/xr.yaml` (machine `otter` in `machines`, with `vmSize`, `diskSizeGb: 128`, `expires: "2027-03-16"` and `release: 0123456789abcdef0123456789abcdef01234567` all set) and `tests/machines/observed.yaml` (that machine's Workspace, annotated `crossplane.io/composition-resource-name: workspace`, with outputs `public_ip: 203.0.113.10`, `dns_name: otter.example.test` and `expires: "2027-03-16"`, and `Ready` and `Synced` both `True`).
  - `crossplane composition render xr.yaml composition.yaml <both function files>` gives a Workspace with:
    - `module == "git::https://github.com/example/talos-azure-base.git?ref=0123456789abcdef0123456789abcdef01234567"`, `entrypoint == "infra/machine"`
    - `varmap.name == "otter"`, `vm_size == "Standard_D4ads_v5"`, `os_disk_size_gb == 128`, `expires == "2027-03-16"`, `resource_group_name == "rg-test"`
    - `writeConnectionSecretToRef.name == "otter-kubeconfig"`
  - The same with `--observed-resources observed.yaml` gives an XR with `status.address == "203.0.113.10"`, `status.dnsName == "otter.example.test"` and a `Ready` condition `True`.
  - `crossplane resource validate <xrd.yaml>,<provider.yaml> <both render outputs>` reports 0 failure cases and 0 missing schemas.

- [ ] **Step 6: Run it**

Run: `nix run .#test-machines`
Expected: ends with `test-machines: ok`. On a failure, fix the composition, not the test.

- [ ] **Step 7: Commit**

```bash
git add nix/crossplane.nix flake.nix nix/checks.nix versions.json tests/test_versions.sh tests/test_crossplane_manifests.sh scripts/test-machines.sh tests/machines Taskfile.yml
git commit -m "feat(machines): Crossplane API, composition and provider runtime manifests"
```

---

### Task 9: The `install` command

**Files:**
- Modify: `scripts/machines.sh`, `tests/test_machines.sh`, `Taskfile.yml` (`machines:install`)

**Interfaces:**
- Consumes: the manifest directories (Task 8).
- Produces: `machines.sh install`.

`install`:
1. `need_settings` and `need_release`.
2. Refuse when `git status --porcelain --untracked-files=no` is not empty ("commit your changes first").
3. Refuse when `git rev-parse HEAD` differs from `MACHINES_RELEASE` ("the flake was evaluated for a different commit; run it again").
4. Find the remote whose `git remote get-url` names the same GitHub repo as `moduleRepo` (HTTPS or SSH form, with or without `.git`). Without one, die with "add <moduleRepo> as a git remote".
5. `git fetch --quiet <remote>`, then refuse unless `git branch -r --contains HEAD --list '<remote>/*'` prints something ("push <commit> to <owner>/<repo> first: machines are built from commits on GitHub").
6. Say the kubeconfig's server and context.
7. `helm upgrade --install crossplane "$CROSSPLANE_CHART" -n crossplane-system --create-namespace --wait --timeout 10m`.
8. `kubectl apply --server-side --field-manager=talos-machines -f "$MACHINES_MANIFESTS/10-packages"`.
9. `kubectl wait --for=condition=Healthy` on the provider and both functions (`--timeout=10m`).
10. `kubectl wait --for=condition=Established crd/workspaces.opentofu.m.upbound.io crd/providerconfigs.opentofu.m.upbound.io`.
11. Apply `20-base`, then `30-api`, then `kubectl wait --for=condition=Established xrd/talosmachines.cluster.opendefence.fi --timeout=5m`.
12. Say "installed <commit>; new machines are built from it". When Secret `machines/git-credentials` is missing, also say "run task machines:github-token before creating machines".

- [ ] **Step 1: Write the failing tests** in `tests/test_machines.sh`. They run in a temporary git repo whose remote `origin` is `https://github.com/example/talos-azure-base.git`, redirected with `git config url.<path to a local bare repo>.insteadOf https://github.com/example/talos-azure-base.git`, so a fetch never touches the network. `MACHINES_RELEASE` is set to the repo's HEAD.
  - An uncommitted change to a tracked file: fails with `commit`, and calls neither `helm` nor `kubectl`.
  - A HEAD not pushed to the bare repo: fails with `push`, and calls neither.
  - No remote naming the repo: fails with `add https://github.com/example/talos-azure-base.git`.
  - A `MACHINES_RELEASE` that differs from HEAD: fails with `different commit`.
  - Settings errors: fails, and calls neither.
  - A pushed HEAD: succeeds. The stub call log has `helm upgrade --install crossplane` before the first `kubectl apply`, and the `20-base` apply before the `30-api` apply. When the stub says `git-credentials` is missing, the output contains `task machines:github-token`.

- [ ] **Step 2: Run them to make sure they fail**

Run: `bash -euo pipefail tests/test_machines.sh`
Expected: FAIL at the first `install` assertion.

- [ ] **Step 3: Implement `install`** as described above.

- [ ] **Step 4: Run them to make sure they pass**

Run: `bash -euo pipefail tests/test_machines.sh && nix flake check -L 2>&1 | tail -2`
Expected: pass.

- [ ] **Step 5: Commit**

```bash
git add scripts/machines.sh tests/test_machines.sh Taskfile.yml
git commit -m "feat(machines): install the API from a commit that is on GitHub"
```

---

### Task 10: The `kubeconfig`, `delete` and `unstick` commands

**Files:**
- Modify: `scripts/machines.sh`, `tests/test_machines.sh`, `Taskfile.yml` (`machines:kubeconfig`, `machines:delete`, `machines:unstick`, each taking `-- NAME`)

**Interfaces:**
- Produces: `machines.sh kubeconfig NAME [DIR]`, `machines.sh delete NAME` and `machines.sh unstick NAME`. The Workspace of a machine is found with `kubectl -n machines get workspace -l crossplane.io/composite=NAME -o name`.

`kubeconfig`:
- Default directory `$MACHINES_OUT/NAME`. Writes `kubeconfig` and `talosconfig` from Secret `NAME-kubeconfig` with `umask 077`.
- Prints only `export KUBECONFIG=<abs>` and `export TALOSCONFIG=<abs>` on stdout.
- Without the Secret, it fails with "NAME has no kubeconfig yet: it is not Ready (kubectl -n machines get talosmachine NAME)".

`delete`:
- Fails if there is no such machine.
- Otherwise it runs `kubectl -n machines delete talosmachine NAME --cascade=foreground --timeout=45m`.
- On failure it prints the Workspace's `Synced` message and exits 1. When that message contains `cannot determine creation result`, it adds "run: task machines:unstick -- NAME".
- On success, unless `MACHINES_SKIP_AZURE_CHECK=1`, it lists leftovers with `az resource list -g <resourceGroup> --query "[?tags.\"talos-machine\"=='NAME' || name=='NAME-os'].[type,name]" -o tsv` and, with DNS, `az network dns record-set list -g <dns.resourceGroup> -z <dns.zone> --query "[?name=='NAME' || name=='*.NAME'].name" -o tsv`. It exits 1 if anything is listed, and otherwise says "nothing tagged NAME remains".

`unstick`:
- Requires exactly one Workspace.
- Refuses, changing nothing, unless the `Synced` message contains `cannot determine creation result`.
- Otherwise it runs `kubectl annotate <ws> crossplane.io/external-create-pending-`, then `kubectl annotate --overwrite <ws> crossplane.io/reconcile-requested-at=$(date -u +%Y-%m-%dT%H:%M:%SZ)`.
- It then prints the spec's advice: if the retry fails because an Azure resource already exists, delete the machine and create it again.

- [ ] **Step 1: Write the failing tests** in `tests/test_machines.sh`, with stubbed `kubectl` and `az`:
  - `kubeconfig otter "$T/k"` writes both files with mode `600`, and stdout is exactly the two export lines.
  - Without the Secret, `kubeconfig otter` fails with `not Ready`.
  - `delete otter` when the stub delete times out and the Workspace message is `cannot determine creation result - remove the crossplane.io/external-create-pending annotation if it is safe to proceed` exits 1, and the output contains that message and `task machines:unstick -- otter`.
  - `delete otter` when the delete succeeds and `az` lists `Microsoft.Compute/disks	otter-os` exits 1 and shows `otter-os`.
  - `delete otter` when the delete succeeds and `az` lists nothing exits 0 with `nothing tagged otter remains`.
  - `delete otter` with `MACHINES_SKIP_AZURE_CHECK=1` never calls `az`.
  - `unstick otter` when the message is `apply failed: ...` exits 1, and the log has no `annotate`.
  - `unstick otter` when it is stuck runs both `annotate` calls in that order.

- [ ] **Step 2: Run them to make sure they fail**

Run: `bash -euo pipefail tests/test_machines.sh`
Expected: FAIL at the first `kubeconfig` assertion.

- [ ] **Step 3: Implement the three commands** as described above.

- [ ] **Step 4: Run them to make sure they pass**

Run: `bash -euo pipefail tests/test_machines.sh && nix flake check -L 2>&1 | tail -2`
Expected: pass.

- [ ] **Step 5: Commit**

```bash
git add scripts/machines.sh tests/test_machines.sh Taskfile.yml
git commit -m "feat(machines): kubeconfig, delete with leftover check, and unstick"
```

---

### Task 11: The end-to-end run on the local VM, with a stub root

**Files:**
- Create: `tests/machine-stub/{main.tf,variables.tf,outputs.tf,versions.tf,.terraform.lock.hcl}`, `scripts/machines-e2e.sh`
- Modify: `flake.nix` (the `machines-e2e` app), `scripts/test-tf.sh` (validate the stub), `Taskfile.yml` (`test:machines:e2e`)

**Interfaces:**
- Consumes: everything in `machines.sh` (Tasks 1, 2, 7, 9 and 10) and `render` with `machineRoot = "tests/machine-stub"` (Task 8).
- Produces: the flake app `machines-e2e`. It runs `scripts/machines-e2e.sh` with the `machines.sh` contract (test settings, stub manifests, `MACHINES_SKIP_AZURE_CHECK=1`) and `MACHINES_SH` pointing at the script.

The stub root declares the eight inputs of `infra/machine` with the same types and defaults, and has one `time_sleep` with `create_duration = startswith(var.name, "slow-") ? "90s" : "1s"`. Its outputs are `kubeconfig = "stub-kubeconfig-${var.name}"` and `talosconfig = "stub-talosconfig-${var.name}"` (sensitive), `public_ip = "203.0.113.1"`, `dns_name = ""`, `endpoint = "https://203.0.113.1:6443"` and `expires = coalesce(var.expires, "2027-01-01")`. It requires `hashicorp/time ~> 0.14`, with a lock file for both registries.

`scripts/machines-e2e.sh` always sets `KUBECONFIG=$PWD/_out/vmtest/kubeconfig`, so it can never touch another cluster. Without that file it dies with "start the local VM first: task vm:up". After `install`, without Secret `machines/git-credentials` it dies with "run task machines:github-token, then run this again". It stops at the first failed check, saying which, and waits with `kubectl wait` or a polling loop, each with the timeout given:
1. `install` succeeds. The provider pod's container names include `azure-token`.
2. Applying a `TalosMachine` named `ot.ter` in `machines` is refused with `a machine name is`. One named `e2e-elsewhere` in `default` is refused with `machines live in the machines namespace`.
3. `e2e-quick` (`spec: {}`) is Ready within 5m.
   - `.spec.release == $MACHINES_RELEASE` and `.spec.vmSize == "Standard_D4ads_v5"`.
   - `.status.address == "203.0.113.1"`.
   - Secret `e2e-quick-kubeconfig` decodes to `stub-kubeconfig-e2e-quick` and `stub-talosconfig-e2e-quick`.
   - `kubeconfig e2e-quick` writes them.
4. `kubectl patch` of `spec.vmSize` and of `spec.release` on `e2e-quick` is refused with `cannot change after creation`.
5. Delete the provider pod, which empties its copies of the code, and wait until it runs again (5m). Step 7's delete of `e2e-quick` then proves that an existing machine is fetched again from GitHub.
6. Create `slow-e2e`. Wait (2m) until its Workspace has the annotation `crossplane.io/external-create-pending`, then delete the provider pod. Wait (5m) until the Workspace's `Synced` message contains `cannot determine creation result`. Then `unstick slow-e2e`, and wait for Ready (5m).
7. `delete e2e-quick` and `delete slow-e2e` both exit 0. Afterwards, `machines` has no Workspace labelled for either, no Secret `e2e-quick-kubeconfig` or `slow-e2e-kubeconfig`, and no Secret or Lease whose name contains either machine's Workspace name.
8. Print `e2e: all checks passed`.

- [ ] **Step 1: Write the stub root and `scripts/machines-e2e.sh`.** Add the stub to the `roots` in `scripts/test-tf.sh`, and wire the app and task.

- [ ] **Step 2: Check them offline**

Run: `nix run .#test-tf && nix flake check -L 2>&1 | tail -2`
Expected: pass.

- [ ] **Step 3: Commit and push, because the cluster fetches from GitHub**

```bash
git add tests/machine-stub scripts/machines-e2e.sh flake.nix scripts/test-tf.sh Taskfile.yml
git commit -m "test(machines): end-to-end run against the local VM with a stub root"
git push
```

- [ ] **Step 4: Run it against the local VM**

Run: `nix run .#vm -- up && nix run .#machines-e2e` (the first time, run `task machines:github-token` with `KUBECONFIG` set to the VM when the run asks for it)
Expected: `e2e: all checks passed`. A failure in checks 1, 3, 5 or 6 usually means the provider runtime or the composition is wrong. Fix it in Task 8's code, commit, push, and run again; rerunning on the same VM is fine.

- [ ] **Step 5: Commit any fixes the run needed,** each with a message naming what the run showed.

---

### Task 12: The Azure management root and its command

**Files:**
- Create: `infra/management/{main.tf,variables.tf,outputs.tf,versions.tf,backend.tf,.terraform.lock.hcl}`, `scripts/management.sh`, `tests/test_management.sh`
- Modify: `machines.nix` and `tests/machines-settings.nix` (a `management = { name = "talos-mgmt"; identityId = null; }` setting), `nix/crossplane.nix` (validate it, and add `managementTfvars = settings: derivation`), `nix/checks.nix` (expectations), `flake.nix` (the `management` app), `scripts/test-tf.sh`, `tests/test_no_new_groups.sh`, `Taskfile.yml` (`management:plan`, `management:apply`, `management:destroy`, `management:env`)

**Interfaces:**
- Consumes: the module (Task 4). It uses `public_ports = false` and `wildcard_dns = false`, and passes `identity_id`.
- Produces: `management.sh plan|apply|destroy|env` with env `MANAGEMENT_TFVARS` (a JSON path with `name`, `resource_group_name`, `image_id`, `admin_cidrs`, optional `dns` and optional `identity_id`), `MACHINES_SETTINGS` and `MACHINES_SETTINGS_ERRORS`. `backend.tf` is `terraform { backend "local" { path = "../../_out/management/terraform.tfstate" } }`.

- [ ] **Step 1: Write the failing tests.**
  - Nix expectations: "a management name that breaks the machine-name rule is reported" and "a management identity that is not a resource id is reported".
  - `tests/test_management.sh`, with a stubbed `tofu`:
    - `apply` runs `tofu -chdir=infra/management init -input=false`, then `tofu -chdir=infra/management apply -var-file=$MANAGEMENT_TFVARS` with `ARM_SUBSCRIPTION_ID` exported from settings.
    - Settings errors stop it before `tofu` runs.
    - `env` writes `_out/management/kubeconfig` and `talosconfig` with mode `600` from `tofu output -raw`, and prints only the two export lines.
  - `tests/test_no_new_groups.sh` now also covers `infra/management`.

- [ ] **Step 2: Run them to make sure they fail**

Run: `bash -euo pipefail tests/test_management.sh; nix flake check -L 2>&1 | grep -c error`
Expected: FAIL, and errors are reported.

- [ ] **Step 3: Implement the root, the script, the validation, the app and the tasks.**

- [ ] **Step 4: Run them to make sure they pass**

Run: `nix run .#test-tf && nix flake check -L 2>&1 | tail -2`
Expected: pass.

- [ ] **Step 5: Commit**

```bash
git add infra/management scripts/management.sh tests/test_management.sh machines.nix tests/machines-settings.nix nix/crossplane.nix nix/checks.nix flake.nix scripts/test-tf.sh tests/test_no_new_groups.sh Taskfile.yml
git commit -m "feat(infra): the Azure management VM root and its command"
```

---

### Task 13: README, CI and the Azure checklist

**Files:**
- Modify: `README.md`, `.github/workflows/ci.yml`

- [ ] **Step 1: Write the README section** "Machines on request", in the style of the existing sections:
  - **What it is.**
  - **Preconditions with the exact permissions:**
    - Contributor on the resource group, or Network Contributor plus Virtual Machine Contributor.
    - Reader on the image if it is elsewhere.
    - DNS Zone Contributor on the zone when DNS is on.
    - `Microsoft.Compute` and `Microsoft.Network` registered, because azurerm 5 registers nothing.
    - The repo on GitHub with the commit pushed, and a fine-grained token limited to that repo with contents read-only.
    - For production: a ready-made identity holding those roles, and the right to attach it.
  - **The settings**, marking `subscriptionId`, `resourceGroup`, `dns` and `moduleRepo` as never to change while machines exist.
  - **The demo walkthrough:** `task vm:up`, then `task machines:token` in its own terminal, then `task machines:install`, then `task machines:github-token`, then the six-line `kubectl apply`, `kubectl -n machines get talosmachines`, `task machines:kubeconfig -- NAME` and `task machines:delete -- NAME`.
  - **The commands table.**
  - **When a machine sticks:** unstick; a commit gone from GitHub (force-push, deleted branch) blocks a delete until it is pushed again; finding leftovers by tag.
  - **Known limits, from the spec:**
    - Ready goes stale.
    - Nothing shows during a first apply.
    - The provider can read every Secret.
    - The state holds the CA keys.
    - The token is the owner's full access for its lifetime, held in the provider pod.
    - Without the token command running, every machine shows `Synced=False` until it runs again.
    - An unreachable machine keeps one provider worker busy, because each of its plans waits up to 10 minutes for the health check. Other machines go on with the remaining workers.
  - **The Azure management VM:** `task management:apply`, then add its address to `adminCidrs` and install again.
  - **A checklist of what has not run in Azure**, in the style of section 11. It has one line per demo check from the spec's "How we will know it works", plus the name clash and the provider restart during a real apply.

- [ ] **Step 2: Add a CI job** `crossplane`: checkout, `cachix/install-nix-action` (the same pinned SHA as the `check` job), and `nix run .#test-machines`.

- [ ] **Step 3: Check that every task named in the README exists**

Run: `grep -o 'task [a-z:]*' README.md | sort -u | while read -r _ t; do task --list-all | grep -q "^\* $t:" || echo "missing $t"; done`
Expected: no output.

- [ ] **Step 4: Commit**

```bash
git add README.md .github/workflows/ci.yml
git commit -m "docs: machines on request, its preconditions and the Azure checklist"
```

---

### Task 14: The demo in Azure, with the owner

This uses the local VM as the management cluster and the owner's own settings, and walks the README checklist. Results and times go into `docs/research/2026-12-16-azure-trials.md`, and each passed item is ticked in the README. Something that fails is fixed in the task that owns it, committed, and checked again.

- [ ] **Step 1: Set up.** `task vm:up`. Run `task machines:token` in a second terminal. Then `eval "$(nix run .#vm -- env)"`, `task machines:install` and `task machines:github-token`. HEAD is pushed. The owner's workstation address is in `adminCidrs`.
- [ ] **Step 2: Two machines together.** Apply `demo-1` and `demo-2` in one `kubectl apply`. Time how long until both are Ready, and compare it with trial 2's single apply. During the applies, record the provider pod's peak memory with `kubectl top pod -n crossplane-system` and its free disk with `kubectl -n crossplane-system exec <pod> -c package-runtime -- df -h /tofu` (spec item 10).
- [ ] **Step 3: Kubeconfig.** `task machines:kubeconfig -- demo-1`, then `kubectl get nodes` against the machine through its API endpoint.
- [ ] **Step 4: DNS, if on.** The four names from the spec resolve to `demo-1`'s address.
- [ ] **Step 5: Ports.** A public port answers from anywhere. 6443 and 50000 do not answer from outside the admin networks: test from a host outside them, such as Azure Cloud Shell.
- [ ] **Step 6: No re-apply.** After the next poll (30 min, or set `crossplane.io/reconcile-requested-at`), the provider log shows a plan and no apply for `demo-1`.
- [ ] **Step 7: A newer release.** Make a trivial commit, push it, then `task machines:install`. `demo-1`'s `spec.release` and its Workspace's `module` are unchanged, and there is no apply. A new machine gets the new release.
- [ ] **Step 8: Delete.** `task machines:delete -- demo-2` reports "nothing tagged demo-2 remains". Compare `az resource list -g <rg> -o tsv` before and after: nothing else in the group changed.
- [ ] **Step 9: A name clash.** Create a stand-in for an existing resource with `az network public-ip create -g <rg> -n clash-pip --sku Standard`, then apply a `TalosMachine` named `clash`. Its Workspace reports that the resource already exists. `az network public-ip show -g <rg> -n clash-pip` shows the address unchanged. `task machines:delete -- clash` completes. Delete `clash-pip` by hand afterwards.
- [ ] **Step 10: A provider restart during a real first apply** (spec item 8). Apply `demo-3`. When its Workspace has `crossplane.io/external-create-pending`, delete the provider pod. Then run `task machines:unstick -- demo-3` and record whether the retry finishes or fails with "already exists". If it fails, run `task machines:delete -- demo-3`, record what the leftover listing shows, and remove the leftovers with `az`.
- [ ] **Step 11: Delete a stopped machine.** `az vm deallocate` `demo-1`, then `task machines:delete -- demo-1` completes. Record how long it took.
- [ ] **Step 12: Commit the results**

```bash
git add docs/research/2026-12-16-azure-trials.md README.md
git commit -m "docs: demo results in Azure"
```
