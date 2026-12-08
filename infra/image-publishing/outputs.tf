# Each output except gallery_image_definition_id is a variable of the GitHub
# environment the publish job runs in. See README.md for the names.

output "client_id" {
  value       = azurerm_user_assigned_identity.publisher.client_id
  description = "Client ID of the publisher identity. AZURE_CLIENT_ID."
}

output "tenant_id" {
  value       = azurerm_user_assigned_identity.publisher.tenant_id
  description = "Tenant of the publisher identity. AZURE_TENANT_ID."
}

output "subscription_id" {
  value       = data.azurerm_client_config.current.subscription_id
  description = "Subscription holding these resources. AZURE_SUBSCRIPTION_ID."
}

output "resource_group_name" {
  value       = azurerm_resource_group.this.name
  description = "Resource group holding these resources. AZURE_RESOURCE_GROUP."
}

output "storage_account_name" {
  value       = azurerm_storage_account.this.name
  description = "Storage account for VHD blobs. AZURE_STORAGE_ACCOUNT."
}

output "storage_container_name" {
  value       = azurerm_storage_container.vhds.name
  description = "Private container for VHD blobs. AZURE_STORAGE_CONTAINER."
}

output "gallery_name" {
  value       = azurerm_shared_image_gallery.this.name
  description = "Compute Gallery name. AZURE_GALLERY_NAME."
}

output "image_definition_name" {
  value       = azurerm_shared_image.talos.name
  description = "Image definition name. AZURE_IMAGE_DEFINITION."
}

output "location" {
  value       = azurerm_resource_group.this.location
  description = "Region of these resources and of published image versions. AZURE_LOCATION."
}

output "gallery_image_definition_id" {
  value       = azurerm_shared_image.talos.id
  description = "Image definition ID, without a version. Input gallery_image_definition_id of examples/azure-vm."
}
