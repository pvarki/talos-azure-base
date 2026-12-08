# Runs alone, in its own state, so the size check is pinned on the first-run
# path: nothing exists yet and the failure must come before any node-facing
# resource. Everything that talks to a node is overridden.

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

run "oversized_custom_data_fails" {
  command = apply
  variables {
    config_patches = [yamlencode({ machine = { nodeAnnotations = { pad = replace(format("%60000s", ""), " ", "x") } } })]
  }
  expect_failures = [terraform_data.custom_data_size]
}
