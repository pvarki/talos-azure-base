locals {
  versions           = jsondecode(file("${path.module}/../../versions.json"))
  talos_version      = coalesce(var.talos_version, local.versions.talos)
  kubernetes_version = coalesce(var.kubernetes_version, local.versions.kubernetes)

  # Azure caps custom-data at 64 KiB and does not say whether before or after
  # base64, so budget for 48 KiB of raw config.
  custom_data_budget = 49152
}

resource "talos_machine_secrets" "this" {
  talos_version = local.talos_version
}

data "talos_machine_configuration" "base" {
  cluster_name       = var.cluster_name
  cluster_endpoint   = var.cluster_endpoint
  machine_type       = "controlplane"
  machine_secrets    = talos_machine_secrets.this.machine_secrets
  talos_version      = local.talos_version
  kubernetes_version = local.kubernetes_version
  config_patches     = local.base_patches
  docs               = false
  examples           = false
}

data "talos_machine_configuration" "full" {
  cluster_name       = var.cluster_name
  cluster_endpoint   = var.cluster_endpoint
  machine_type       = "controlplane"
  machine_secrets    = talos_machine_secrets.this.machine_secrets
  talos_version      = local.talos_version
  kubernetes_version = local.kubernetes_version
  config_patches     = local.full_patches
  docs               = false
  examples           = false
}

resource "terraform_data" "custom_data_size" {
  input = nonsensitive(length(data.talos_machine_configuration.base.machine_configuration))

  lifecycle {
    precondition {
      condition     = nonsensitive(length(data.talos_machine_configuration.base.machine_configuration)) <= local.custom_data_budget
      error_message = "The base machine config is ${nonsensitive(length(data.talos_machine_configuration.base.machine_configuration))} bytes, over the ${local.custom_data_budget}-byte custom-data budget. Move large patches out of config_patches."
    }
  }
}

# A new VM is a fresh node: apply, bootstrap and kubeconfig run again.
resource "terraform_data" "vm" {
  triggers_replace = var.vm_id
}

resource "talos_machine_configuration_apply" "this" {
  client_configuration        = talos_machine_secrets.this.client_configuration
  machine_configuration_input = data.talos_machine_configuration.full.machine_configuration
  node                        = var.node

  depends_on = [terraform_data.custom_data_size]

  lifecycle {
    replace_triggered_by = [terraform_data.vm]
  }
}

resource "talos_machine_bootstrap" "this" {
  client_configuration = talos_machine_secrets.this.client_configuration
  node                 = var.node

  depends_on = [talos_machine_configuration_apply.this]

  lifecycle {
    replace_triggered_by = [terraform_data.vm]
  }
}

resource "talos_cluster_kubeconfig" "this" {
  client_configuration = talos_machine_secrets.this.client_configuration
  node                 = var.node

  depends_on = [talos_machine_bootstrap.this]

  lifecycle {
    replace_triggered_by = [terraform_data.vm]
  }
}

data "talos_cluster_health" "this" {
  count = var.wait_for_health ? 1 : 0

  client_configuration = talos_machine_secrets.this.client_configuration
  endpoints            = [var.node]
  control_plane_nodes  = [var.node_internal_ip]

  depends_on = [talos_cluster_kubeconfig.this]
}

data "talos_client_configuration" "this" {
  cluster_name         = var.cluster_name
  client_configuration = talos_machine_secrets.this.client_configuration
  endpoints            = [var.node]
  nodes                = [var.node]
}
