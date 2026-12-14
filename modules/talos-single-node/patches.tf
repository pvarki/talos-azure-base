locals {
  static_patches = [
    for f in sort(fileset("${path.module}/patches", "*.yaml")) : file("${path.module}/patches/${f}")
  ]

  # Talos API certificate (v1alpha1) and kube-apiserver certificate.
  cert_sans_patches = length(var.cert_sans) == 0 ? [] : [
    yamlencode({ machine = { certSANs = var.cert_sans } }),
    yamlencode({ apiVersion = "v1alpha1", kind = "KubeAPIServerConfig", certExtraSANs = var.cert_sans }),
  ]

  manifest_patches = [
    for m in ["cilium", "local-path-provisioner", "metrics-server", "runtime-class-kata"] : yamlencode({
      apiVersion = "v1alpha1"
      kind       = "KubeInlineManifestConfig"
      name       = m
      manifest   = file("${path.module}/manifests/${m}.yaml")
    })
  ]

  # The base config goes in custom-data; the add-on manifests are too big for
  # it and are pushed over the Talos API. Caller's patches always go last.
  base_patches = concat(local.static_patches, local.cert_sans_patches, var.config_patches)
  full_patches = concat(local.static_patches, local.cert_sans_patches, local.manifest_patches, var.config_patches)
}
