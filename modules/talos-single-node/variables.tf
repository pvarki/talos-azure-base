variable "cluster_name" {
  type        = string
  description = "Cluster name."
}

variable "cluster_endpoint" {
  type        = string
  description = "Kubernetes API endpoint, `https://<name-or-ip>:6443`. Must be known before the VM exists."
}

variable "node" {
  type        = string
  description = "Address the Talos API is reached on."
}

variable "node_internal_ip" {
  type        = string
  description = "The VM's private IP, used by the health check."
}

variable "vm_id" {
  type        = string
  description = "VM resource ID. A change re-runs the bring-up."
}

variable "cert_sans" {
  type        = list(string)
  default     = []
  description = "Extra names for the API server and Talos API certificates."
}

variable "config_patches" {
  type        = list(string)
  default     = []
  description = "Extra machine config patches, applied last."
}

variable "wait_for_health" {
  type        = bool
  default     = true
  description = "Run the health check before returning the kubeconfig."
}

variable "talos_version" {
  type        = string
  default     = null
  description = "Talos version contract. Defaults to versions.json."
}

variable "kubernetes_version" {
  type        = string
  default     = null
  description = "Kubernetes version. Defaults to versions.json."
}
