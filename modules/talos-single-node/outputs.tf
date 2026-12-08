output "custom_data" {
  description = "Base machine config, base64-encoded, for `azurerm_linux_virtual_machine.custom_data`. Depends only on the secrets and the inputs."
  value       = base64encode(data.talos_machine_configuration.base.machine_configuration)
  sensitive   = true
  depends_on  = [terraform_data.custom_data_size]
}

output "kubeconfig" {
  description = "Admin kubeconfig. Returned after the health check when wait_for_health is set."
  value       = talos_cluster_kubeconfig.this.kubeconfig_raw
  sensitive   = true
  depends_on  = [data.talos_cluster_health.this]
}

output "talosconfig" {
  description = "talosctl client config for the node."
  value       = data.talos_client_configuration.this.talos_config
  sensitive   = true
}

output "image_version" {
  description = "Gallery image version that matches this module's add-ons and Talos version."
  value       = local.versions.image_version
}
