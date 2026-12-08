# Example: single-node Talos on an Azure VM

A complete Terraform root that creates a Talos VM from the gallery image and
turns it into a single-node cluster with the `talos-single-node` module. It is
the reference for wiring a real pipeline.

**This example has not been applied in Azure yet.** It passes `fmt` and
`validate` under Terraform and OpenTofu, and nothing more.

## What it creates

- A resource group, a virtual network and a subnet.
- A network security group that allows TCP 50000 (Talos API) and 6443
  (Kubernetes API) from `admin_cidr` only.
- A static Standard public IP, created before the VM so the cluster endpoint
  (`https://<public-ip>:6443`) is known in advance.
- A network interface with a static private address (`10.0.1.10`).
- A Linux VM from the gallery image version the module asks for
  (`<gallery_image_definition_id>/versions/<module image_version>`), with the
  module's base machine config as custom data. Custom data is in
  `ignore_changes`, because Talos reads it only on first boot. The VM agent and
  extensions are off. The SSH key Azure requires is generated and never used.
- The module call, which pushes the add-ons, bootstraps the node and waits for
  it to be healthy.

## Variables

| Name | Default | Description |
|------|---------|-------------|
| `location` | | Azure region. The image version must be replicated there. |
| `resource_group_name` | | Resource group to create. |
| `name` | | Cluster name, also used for the Azure resources. |
| `admin_cidr` | | Address range allowed to reach ports 50000 and 6443. |
| `gallery_image_definition_id` | | Gallery image definition ID, without `/versions/...`. |
| `vm_size` | `Standard_D4s_v5` | VM size. |
| `os_disk_size_gb` | `64` | OS disk size. Holds the image cache and all local-path volumes. |

## Getting the kubeconfig out

```sh
terraform output -raw kubeconfig > kubeconfig
terraform output -raw talosconfig > talosconfig
export KUBECONFIG=$PWD/kubeconfig
kubectl get nodes
```

`public_ip` is the node's address.

## Using this in a pipeline

The example sources the module by relative path. A real pipeline sources it by
git ref instead, and the ref decides the image version:

```hcl
module "talos" {
  source = "git::https://github.com/<org>/<repo>.git//modules/talos-single-node?ref=vX.Y.Z"
  # ...
}
```

The module checks the size of the base config before it is used. On a first
run the check fails at apply, not at plan, because the config is only rendered
once the cluster secrets exist.
