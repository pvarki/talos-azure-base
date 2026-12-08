variable "location" {
  type        = string
  description = "Azure region. Must be one the gallery image version is replicated to."
}

variable "resource_group_name" {
  type        = string
  description = "Name of the resource group this root creates."
}

variable "name" {
  type        = string
  description = "Cluster name, also used to name the Azure resources."
}

variable "admin_cidr" {
  type        = string
  description = "Address range allowed to reach the Talos API (50000) and the Kubernetes API (6443)."
}

variable "gallery_image_definition_id" {
  type        = string
  description = "Resource ID of the gallery image definition, without a version. The version comes from the module."
}

variable "vm_size" {
  type        = string
  default     = "Standard_D4s_v5"
  description = "VM size."
}

variable "os_disk_size_gb" {
  type        = number
  default     = 64
  description = "OS disk size. Holds the image, its image cache and every local-path volume."
}
