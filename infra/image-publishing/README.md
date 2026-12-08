# One-time Azure resources for image publishing

The Azure resources the GitHub publish workflow needs. The owner applies this
root once, by hand, and then copies its outputs into the GitHub environment's
variables. It is kept apart from the module and the example, which
deployments use.

**This root has not been applied yet.** It passes `fmt` and `validate` under
Terraform and OpenTofu, and nothing more.

## What it creates

- A dedicated resource group that holds everything below.
- A storage account (Standard, LRS, TLS 1.2) that allows no public blob access,
  and a private container `vhds` for the VHD page blobs.
- An Azure Compute Gallery and one image definition in it: Linux, x64, Hyper-V
  generation V2, generalized, with no Trusted Launch or confidential VM
  settings, because the image is not SecureBoot-signed. Each release is
  published as a version of this definition.
- A user-assigned managed identity for CI, with a federated credential that
  trusts GitHub Actions OIDC tokens with the subject
  `repo:<github_repository>:environment:<github_environment>`. Federated
  credentials match the subject exactly and cannot match tag patterns, which
  is why the publish job runs in a GitHub environment.
- Role assignments for that identity: `Contributor` on the resource group
  (to create image versions) and `Storage Blob Data Contributor` on the
  storage account (to upload blobs).

The gallery and the deployments are assumed to share a tenant and a
subscription. Sharing the gallery across tenants is out of scope.

## Variables

| Name | Default | Description |
|------|---------|-------------|
| `location` | | Azure region for everything here, and the region image versions are replicated to. |
| `resource_group_name` | | Resource group to create. |
| `storage_account_name` | | Storage account for VHD blobs. Globally unique, 3-24 lowercase letters and digits. |
| `gallery_name` | | Compute Gallery name. |
| `image_definition_name` | `talos-azure-base` | Image definition in the gallery. |
| `image_publisher` | `opendefence` | Publisher in the image definition's identifier. A label only. |
| `image_offer` | `talos` | Offer in the image definition's identifier. A label only. |
| `image_sku` | `talos-azure-base` | SKU in the image definition's identifier. A label only. |
| `github_repository` | | Repository whose publish workflow may log in, as `org/repo`. |
| `github_environment` | `publish` | GitHub environment the publish job runs in. |

## Applying it

1. Log in with `az login` as someone who can create role assignments in the
   subscription (Owner, or Contributor plus User Access Administrator).
2. Check that `az account show` names the subscription you intend, then
   name it for the `azurerm` provider, which needs it explicitly:

   ```sh
   export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
   ```

3. Create `terraform.tfvars` with the variables above, then run
   `terraform init` and `terraform apply` (or the same with `tofu`). The
   state is local; keep it somewhere safe. Write `github_repository` with
   the repository's exact casing on GitHub: the federated credential's
   subject is matched case-sensitively, so `MyOrg/repo` and `myorg/repo` are
   different and a wrong case makes the Azure login fail.
4. In the GitHub repository, create an environment named after
   `github_environment` (`publish` by default). The federated credential only
   trusts jobs that run in that environment.
5. Copy the outputs into that environment's variables:

   | Terraform output | GitHub environment variable |
   |---|---|
   | `client_id` | `AZURE_CLIENT_ID` |
   | `tenant_id` | `AZURE_TENANT_ID` |
   | `subscription_id` | `AZURE_SUBSCRIPTION_ID` |
   | `resource_group_name` | `AZURE_RESOURCE_GROUP` |
   | `storage_account_name` | `AZURE_STORAGE_ACCOUNT` |
   | `storage_container_name` | `AZURE_STORAGE_CONTAINER` |
   | `gallery_name` | `AZURE_GALLERY_NAME` |
   | `image_definition_name` | `AZURE_IMAGE_DEFINITION` |
   | `location` | `AZURE_LOCATION` |

   None of these is a secret; CI authenticates with OIDC, not a stored key.

`gallery_image_definition_id` is not a CI variable. It is the value
deployments take as `gallery_image_definition_id`, for example in
[`examples/azure-vm`](../../examples/azure-vm).

## To tighten after the first publish

Shared-key access on the storage account is left at the provider default
(enabled). CI does not use it: it uploads with its managed identity. It is
left on because it is not confirmed that `az sig image-version create
--os-vhd-uri` can read the blob when shared-key access is disabled. Once a
publish has succeeded, try setting `shared_access_key_enabled = false` on the
storage account (and `storage_use_azuread = true` in the provider block, so
Terraform itself stops using the key) and publish again; keep it off if that
works.
