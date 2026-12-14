locals {
  vnet_cidr   = "10.0.0.0/16"
  subnet_cidr = "10.0.1.0/24"
  # Static, so the module knows the node's private address before the VM exists.
  private_ip = cidrhost(local.subnet_cidr, 10)
}

resource "azurerm_resource_group" "this" {
  name     = var.resource_group_name
  location = var.location
}

resource "azurerm_virtual_network" "this" {
  name                = var.name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = [local.vnet_cidr]
}

resource "azurerm_subnet" "this" {
  name                 = var.name
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [local.subnet_cidr]
}

resource "azurerm_network_security_group" "this" {
  name                = var.name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name

  security_rule {
    name                       = "talos-api"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "50000"
    source_address_prefix      = var.admin_cidr
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "kubernetes-api"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "6443"
    source_address_prefix      = var.admin_cidr
    destination_address_prefix = "*"
  }
}

# Created before the VM, so the cluster endpoint, and with it the module's
# custom_data, does not depend on the VM.
resource "azurerm_public_ip" "this" {
  name                = var.name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_network_interface" "this" {
  name                = var.name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name

  ip_configuration {
    name                          = "primary"
    subnet_id                     = azurerm_subnet.this.id
    private_ip_address_allocation = "Static"
    private_ip_address            = local.private_ip
    public_ip_address_id          = azurerm_public_ip.this.id
  }
}

resource "azurerm_network_interface_security_group_association" "this" {
  network_interface_id      = azurerm_network_interface.this.id
  network_security_group_id = azurerm_network_security_group.this.id
}

# azurerm_linux_virtual_machine requires an admin credential. Talos has no SSH
# and ignores it, so this key is a throwaway that is never used.
resource "tls_private_key" "unused" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "azurerm_linux_virtual_machine" "this" {
  name                  = var.name
  location              = azurerm_resource_group.this.location
  resource_group_name   = azurerm_resource_group.this.name
  size                  = var.vm_size
  network_interface_ids = [azurerm_network_interface.this.id]

  # The gallery image version that matches the module's add-ons and Talos version.
  source_image_id = "${var.gallery_image_definition_id}/versions/${module.talos.image_version}"

  custom_data = module.talos.custom_data

  admin_username = "talos"
  admin_ssh_key {
    username   = "talos"
    public_key = tls_private_key.unused.public_key_openssh
  }

  # Talos runs no Azure guest agent.
  provision_vm_agent         = false
  allow_extension_operations = false

  # Talos has no SSH, so the serial log is the only view of a failed first
  # boot. Empty block: managed storage.
  boot_diagnostics {}

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Premium_LRS"
    disk_size_gb         = var.os_disk_size_gb
  }

  lifecycle {
    # Talos reads custom_data only on first boot. Later config changes go over
    # the Talos API, so a custom_data change must not replace the VM.
    ignore_changes = [custom_data]
  }

  depends_on = [azurerm_network_interface_security_group_association.this]
}

module "talos" {
  source = "../../modules/talos-single-node"

  cluster_name     = var.name
  cluster_endpoint = "https://${azurerm_public_ip.this.ip_address}:6443"
  node             = azurerm_public_ip.this.ip_address
  node_internal_ip = local.private_ip
  vm_id            = azurerm_linux_virtual_machine.this.id
  # The public address is NATed by Azure and not on the node's interface.
  cert_sans = [azurerm_public_ip.this.ip_address]
}
