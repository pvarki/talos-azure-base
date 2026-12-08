output "kubeconfig" {
  description = "Admin kubeconfig for the cluster."
  value       = module.talos.kubeconfig
  sensitive   = true
}

output "talosconfig" {
  description = "talosctl client config for the node."
  value       = module.talos.talosconfig
  sensitive   = true
}

output "public_ip" {
  description = "The node's public address."
  value       = azurerm_public_ip.this.ip_address
}
