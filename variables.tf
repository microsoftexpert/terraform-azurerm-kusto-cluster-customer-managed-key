# ---------------------------------------------------------------------------------------------------------------------
# Primary identity
#
# Links a Kusto (Azure Data Explorer) cluster to a customer-managed key, so the cluster's data at rest is encrypted
# under a key the caller controls rather than a platform-managed one.
#
# Note what this does NOT change: whether the data is encrypted. Kusto encrypts data at rest either way. This
# changes WHO HOLDS THE KEY — a governance and revocation question, not an encryption one.
#
# Unlike some other services in this suite, `azurerm_kusto_cluster` has **no inline customer-managed-key block**, so
# this separate resource is the only way to express it and there is no competing declaration to drift against. That is
# a genuinely simpler story than the equivalent Service Bus resource, where an inline block exists and the two forms
# fight over the same field.
# ---------------------------------------------------------------------------------------------------------------------

variable "cluster_id" {
  description = <<-EOT
    The Resource ID of the Kusto cluster to encrypt. Wire this from `terraform-azurerm-kusto-cluster`'s `id` output.

    Immutable: changing it forces a new encryption configuration to be created.
  EOT
  type        = string

  validation {
    condition     = can(regex("^/subscriptions/[^/]+/resourcegroups/[^/]+/providers/microsoft[.]kusto/clusters/[^/]+$", lower(var.cluster_id)))
    error_message = "cluster_id must be a full Kusto cluster Resource ID ending in /providers/Microsoft.Kusto/clusters/<name>. The pattern is anchored at both ends on purpose: a database ID extends the same path, and an unanchored check would accept it."
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# The key — exactly one of the two paths
#
# The provider requires EXACTLY ONE of `key_vault_id` or `managed_hsm_key_id`. Both null is accepted by the schema
# (every field here is optional) and fails at apply, so the check below is enforced at plan time instead.
#
# The cross-field checks live on ONE variable (`key_vault_id`), reading the others one-directionally. Terraform rejects
# validations that reference each other across variables, so splitting them would produce a cycle.
# ---------------------------------------------------------------------------------------------------------------------

variable "key_vault_id" {
  description = <<-EOT
    The Resource ID of the Key Vault holding the encryption key. Defaults to null; supply this **or**
    `managed_hsm_key_id`, never both and never neither.

    A reference to a vault, not key material — nothing secret passes through Terraform configuration or state.

    Whoever controls the key controls access to the data. Revoking or deleting it makes the cluster's data
    unreadable, which is the intended power of a customer-managed key and also its main operational risk: the vault
    joins the availability path of the cluster.

    **The vault MUST have both purge protection and soft delete enabled.** This is not a recommendation — the
    provider reads the vault during the apply and refuses outright with "must be configured for both Purge
    Protection and Soft Delete" if either is off. Two things follow. First, the refusal is deterministic, so a vault
    that works once works every time. Second, the check lives in the provider's create path rather than in its
    schema, so it needs credentials and a live vault: it cannot fire offline, and no amount of local checking will
    surface it before the apply. Set both on the vault first.

    When this is set, `key_name` is required.
  EOT
  type        = string
  default     = null

  validation {
    condition     = (var.key_vault_id == null) != (var.managed_hsm_key_id == null)
    error_message = "Exactly one of key_vault_id or managed_hsm_key_id must be set. Supplying both is a conflict; supplying neither is accepted by the provider's schema and then fails at apply, so it is rejected here instead."
  }

  validation {
    condition     = var.key_vault_id == null ? true : var.key_name != null
    error_message = "key_name is required when key_vault_id is set — a vault reference alone does not identify a key."
  }

  validation {
    condition     = var.key_vault_id != null ? true : var.key_name == null
    error_message = "key_name applies only to the Key Vault path — the provider itself requires key_vault_id whenever key_name is set. On the managed-HSM path the key name is carried inside managed_hsm_key_id, so leave key_name null."
  }

  validation {
    condition     = var.key_vault_id == null ? true : can(regex("^/subscriptions/[^/]+/resourcegroups/[^/]+/providers/microsoft[.]keyvault/vaults/[^/]+$", lower(var.key_vault_id)))
    error_message = "key_vault_id must be a full Key Vault Resource ID ending in /providers/Microsoft.KeyVault/vaults/<name>. A key's own ID or data-plane URI is a different thing and is not accepted here — the key is named separately in key_name."
  }
}

variable "key_name" {
  description = <<-EOT
    The name of the Key Vault key. Required when `key_vault_id` is set; leave null on the managed-HSM path.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.key_name == null ? true : length(trimspace(var.key_name)) > 0
    error_message = "key_name must not be empty or whitespace when set. This mirrors the provider's own check."
  }

  validation {
    condition     = var.key_name == null ? true : !can(regex("^https?://", lower(trimspace(var.key_name))))
    error_message = "key_name is the key's short name, not its Key Vault URI. Pass \"my-key\", not \"https://vault.vault.azure.net/keys/my-key\" — the vault is identified separately by key_vault_id."
  }
}

variable "key_version" {
  description = <<-EOT
    The version of the Key Vault key. Defaults to null.

    **Leaving this null is the better default and is deliberate.** With no version pinned the cluster follows the
    key's current version, so a rotation inside Key Vault takes effect without a Terraform change. Pinning a version
    means every rotation becomes a configuration change that someone has to remember to make — and until they do, the
    cluster keeps using the old key material.

    Pin it only when a control requires the exact key version to be recorded in configuration.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.key_version == null ? true : length(trimspace(var.key_version)) > 0
    error_message = "key_version must not be empty or whitespace when set. Leave it null to follow the key's current version; an empty string is not the same thing as unset in a configuration review."
  }

  validation {
    condition     = var.key_version == null ? true : !can(regex("[/:]", var.key_version))
    error_message = "key_version is the bare version identifier, not a full key URI. Pass \"a1b2c3...\", not \"https://vault.vault.azure.net/keys/my-key/a1b2c3...\"."
  }
}

variable "managed_hsm_key_id" {
  description = <<-EOT
    The versioned key ID of a Managed HSM key. Defaults to null; supply this **or** `key_vault_id`.

    A reference, not key material.

    Choose this path when the key must live in a FIPS 140-2 Level 3 single-tenant HSM rather than the multi-tenant
    Key Vault service. The trade-off is operational: a Managed HSM is a heavier resource to run.

    **Rotation is NOT necessarily manual on this path.** The provider accepts either form of key ID:

      https://<hsm>.managedhsm.azure.net/keys/<key>            versionless - the cluster follows the current version
      https://<hsm>.managedhsm.azure.net/keys/<key>/<version>  versioned   - pinned, and rotation becomes a config change

    Supplying the versionless form gives the same automatic rotation as leaving `key_version` null on the Key Vault
    path, and it is the better default for the same reason. Note this is a **data-plane URI**, not an Azure Resource
    ID - a Managed HSM has both, and only the URI form is accepted here.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.managed_hsm_key_id == null ? true : can(regex("^https://[^/]+/keys/[^/]+(/[^/]+)?$", var.managed_hsm_key_id))
    error_message = "managed_hsm_key_id must be a Managed HSM DATA-PLANE key URI — https://<hsm>.managedhsm.azure.net/keys/<key> or the same with a trailing /<version>. It is not an Azure Resource ID; a Managed HSM has both, and only the URI form identifies a key. The host is not pinned here because it differs by cloud."
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# Which identity reads the key
# ---------------------------------------------------------------------------------------------------------------------

variable "user_identity" {
  description = <<-EOT
    The Resource ID of a user-assigned identity that has access to the key. Defaults to null, in which case the
    cluster's **system-assigned** identity is used.

    Either way the identity must already hold `Get`, `Wrap Key` and `Unwrap Key` on the key. That grant is a
    **separate operation against a different principal** than the one running Terraform, and it is the step most first
    attempts miss — without it the apply fails with a key-access error that reads like a wrong key ID.

    Leaving this null is the simpler choice: the cluster module already defaults to a system-assigned identity, so
    there is one fewer resource to create and grant. Supply a user-assigned identity when the same identity must be
    reused across resources, or when it has to exist before the cluster does.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.user_identity == null ? true : can(regex("^/subscriptions/[^/]+/resourcegroups/[^/]+/providers/microsoft[.]managedidentity/userassignedidentities/[^/]+$", lower(var.user_identity)))
    error_message = "user_identity must be a full user-assigned identity Resource ID ending in /providers/Microsoft.ManagedIdentity/userAssignedIdentities/<name>. Note this takes the identity's RESOURCE ID, not its principal or client ID — all three are commonly to hand and only the Resource ID works."
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# Universal tail — this resource has no name and no tags; it is a 1:1 configuration record for the cluster
# ---------------------------------------------------------------------------------------------------------------------

variable "timeouts" {
  description = <<-EOT
    Optional operation timeouts (Go duration strings, e.g. "45m").
      create = defaults to 30m
      read   = defaults to 5m
      update = defaults to 30m
      delete = defaults to 30m

    Kusto cluster operations are slow relative to most resources — the cluster is a managed compute fleet, not a
    metadata record — and every operation here, including the destroy, is an update to the cluster itself rather
    than a small write to a separate record. The provider's defaults are usually adequate; raise them if an apply
    on a large cluster actually times out.

    Note these are shorter than the principal-assignment resources in the same family, which allow 60m. Timeout
    defaults are set per resource and are not a family-wide constant.
  EOT
  type = object({
    create = optional(string)
    read   = optional(string)
    update = optional(string)
    delete = optional(string)
  })
  default = null

  validation {
    condition = var.timeouts == null ? true : alltrue([
      for v in [var.timeouts.create, var.timeouts.read, var.timeouts.update, var.timeouts.delete] :
      v == null ? true : can(regex("^([0-9]+(ns|us|ms|s|m|h))+$", v))
    ])
    error_message = "Each timeout must be a Go duration string such as \"45m\", \"1h30m\" or \"90s\". A bare number is not a duration and is refused by the provider at apply."
  }
}
