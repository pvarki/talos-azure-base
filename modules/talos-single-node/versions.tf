terraform {
  required_version = ">= 1.7"

  required_providers {
    talos = {
      source = "siderolabs/talos"
      # 0.12 is built on the Talos v1.14 SDK.
      version = "~> 0.12.0"
    }
  }
}
