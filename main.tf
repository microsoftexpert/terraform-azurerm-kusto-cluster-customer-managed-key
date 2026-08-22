# Links a Kusto (Azure Data Explorer) cluster to a customer-managed key. The key stays in Key Vault or a Managed HSM;
# this holds a reference.
#
# `azurerm_kusto_cluster` has no inline customer-managed-key block, so this resource is the only way to express the
# configuration and nothing competes with it — there is no perpetual-diff problem here.
#
# The identity that reads the key (the cluster's system-assigned identity, or `user_identity` when supplied) must
# already hold Get + Wrap Key + Unwrap Key on it. That is a separate grant to a different principal than the one
# running Terraform.
# Whether the cluster follows the key's current version. It is derived rather than read off one argument because
# the two paths pin a version in different places: `key_version` on the Key Vault path, and a trailing version
# segment inside the key URI on the managed-HSM path, where `key_version` is not read at all. Two outputs report
# this fact from opposite directions, so the derivation lives here and neither can drift from the other.
locals {
  key_rotation_is_automatic = (var.managed_hsm_key_id != null
    ? !can(regex("^https://[^/]+/keys/[^/]+/[^/]+$", var.managed_hsm_key_id))
  : var.key_version == null)
}

resource "azurerm_kusto_cluster_customer_managed_key" "this" {
  # Force-new.
  cluster_id = var.cluster_id

  # Exactly one of these two paths is set; enforced at plan time in variables.tf because the schema marks every field
  # optional and would otherwise fail only at apply.
  key_vault_id       = var.key_vault_id
  managed_hsm_key_id = var.managed_hsm_key_id

  # Key Vault path only. key_version left null follows the key's current version, so rotation needs no Terraform change.
  key_name    = var.key_name
  key_version = var.key_version

  # Null means the cluster's system-assigned identity reads the key.
  user_identity = var.user_identity

  dynamic "timeouts" {
    for_each = var.timeouts != null ? [var.timeouts] : []
    content {
      create = try(timeouts.value.create, null)
      read   = try(timeouts.value.read, null)
      update = try(timeouts.value.update, null)
      delete = try(timeouts.value.delete, null)
    }
  }
}
