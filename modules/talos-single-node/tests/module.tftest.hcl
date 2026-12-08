# The secrets and both config renders run for real; they need no network.
# Everything that talks to a node is overridden.

override_resource {
  target = talos_machine_configuration_apply.this
}

override_resource {
  target = talos_machine_bootstrap.this
}

override_resource {
  target = talos_cluster_kubeconfig.this
  values = {
    kubeconfig_raw = "apiVersion: v1\nkind: Config\n"
  }
}

override_data {
  target = data.talos_cluster_health.this
}

variables {
  cluster_name     = "test"
  cluster_endpoint = "https://test.example:6443"
  node             = "203.0.113.10"
  node_internal_ip = "10.0.0.4"
  vm_id            = "vm-a"
  cert_sans        = ["test.example", "203.0.113.10"]
}

run "base_config_is_custom_data" {
  command = apply
  assert {
    condition     = strcontains(base64decode(output.custom_data), "kind: ImageCacheConfig")
    error_message = "custom-data must enable the image cache"
  }
  assert {
    condition     = !strcontains(base64decode(output.custom_data), "KubeInlineManifestConfig")
    error_message = "add-on manifests must not be in custom-data"
  }
  assert {
    condition     = strcontains(base64decode(output.custom_data), "test.example")
    error_message = "cert SANs must be in the config"
  }
  assert {
    condition     = strcontains(base64decode(output.custom_data), "203.0.113.10")
    error_message = "address cert SANs must be in the config"
  }
  assert {
    condition     = !strcontains(base64decode(output.custom_data), "taints:")
    error_message = "the control-plane taint must be dropped so workloads schedule"
  }
  assert {
    condition     = !strcontains(base64decode(output.custom_data), "exclude-from-external-load-balancers")
    error_message = "the exclude-from-external-load-balancers label must be dropped"
  }
  assert {
    condition     = length(base64decode(output.custom_data)) <= 49152
    error_message = "base config must fit the custom-data budget"
  }
  assert {
    condition     = strcontains(data.talos_machine_configuration.full.machine_configuration, "name: cilium")
    error_message = "the pushed config must carry the Cilium manifest"
  }
  assert {
    condition     = talos_machine_configuration_apply.this.node == "203.0.113.10"
    error_message = "apply targets var.node"
  }
  assert {
    condition     = output.image_version == jsondecode(file("${path.module}/../../versions.json")).image_version
    error_message = "image_version comes from versions.json"
  }
  assert {
    condition     = output.kubeconfig == "apiVersion: v1\nkind: Config\n"
    error_message = "kubeconfig comes from talos_cluster_kubeconfig"
  }
  assert {
    condition     = length(data.talos_cluster_health.this) == 1
    error_message = "health check runs by default"
  }
}

run "health_check_can_be_skipped" {
  command = apply
  variables { wait_for_health = false }
  assert {
    condition     = length(data.talos_cluster_health.this) == 0
    error_message = "health check must be optional"
  }
}
