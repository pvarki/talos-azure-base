variable "location" {
  type        = string
  description = "Azure region for every resource here. Image versions are replicated to this region."
}

variable "resource_group_name" {
  type        = string
  description = "Name of the resource group this root creates. It holds everything below."
}

variable "storage_account_name" {
  type        = string
  description = "Storage account for the VHD blobs. Globally unique, 3-24 lowercase letters and digits."

  validation {
    condition     = can(regex("^[a-z0-9]{3,24}$", var.storage_account_name))
    error_message = "storage_account_name must be 3-24 lowercase letters and digits."
  }
}

variable "gallery_name" {
  type        = string
  description = "Azure Compute Gallery name. Letters, digits, dots and underscores."
}

variable "image_definition_name" {
  type        = string
  default     = "talos-azure-base"
  description = "Image definition in the gallery. Each published release becomes a version of it."
}

variable "image_publisher" {
  type        = string
  default     = "opendefence"
  description = "Publisher part of the image definition's identifier. A label only."
}

variable "image_offer" {
  type        = string
  default     = "talos"
  description = "Offer part of the image definition's identifier. A label only."
}

variable "image_sku" {
  type        = string
  default     = "talos-azure-base"
  description = "SKU part of the image definition's identifier. A label only."
}

variable "github_repository" {
  type        = string
  description = "GitHub repository, as org/repo, whose publish workflow may log in to Azure."

  validation {
    condition     = can(regex("^[^/\\s]+/[^/\\s]+$", var.github_repository))
    error_message = "github_repository must be in the form org/repo."
  }
}

variable "github_environment" {
  type        = string
  default     = "publish"
  description = "GitHub environment the publish job runs in. The federated credential trusts only this environment."
}
