# NOTE: the provider exports this resource's `id` as the KUSTO CLUSTER's Resource ID, not a separate encryption-record
# ID. That is a schema quirk worth knowing when reading state or writing an import block — you import with the
# cluster's ID.
output "id" {
  description = "The Resource ID of the encryption configuration. Note the provider sets this to the Kusto cluster's own ID rather than a distinct child ID, which is also what an import block takes."
  value       = azurerm_kusto_cluster_customer_managed_key.this.id
}

output "cluster_id" {
  description = "The Kusto cluster this key applies to."
  value       = azurerm_kusto_cluster_customer_managed_key.this.cluster_id
}

# Emitted so a governance review can read the custody posture without opening the configuration, and without the module
# re-emitting a key reference that Key Vault (or the HSM) owns.
output "uses_managed_hsm" {
  description = "Whether the key lives in a Managed HSM (true) or in Key Vault (false)."
  value       = var.managed_hsm_key_id != null
}

output "key_version_pinned" {
  description = <<-EOT
    Whether a specific key version is pinned. False is usually preferable: the cluster then follows the key's
    current version, so a rotation needs no Terraform change.

    This reads BOTH paths, which is why it is not simply `key_version != null`. On the Key Vault path the version
    is pinned by the `key_version` argument; on the managed-HSM path it is pinned by the key URI carrying a
    trailing version segment, with `key_version` playing no part at all. A version can therefore be pinned while
    `key_version` is null, and `key_version` can be set while nothing is pinned.
  EOT
  value       = !local.key_rotation_is_automatic
}

output "uses_system_assigned_identity" {
  description = "Whether the cluster's system-assigned identity reads the key (true) or a supplied user-assigned identity does (false)."
  value       = var.user_identity == null
}

# The key reference itself is deliberately NOT emitted. It is a reference rather than material, so it is not secret --
# but re-emitting it invites a consumer to treat this module as the source of truth for the key when Key Vault is.

# --- Facts verified in the provider source, consequential and inferable from nothing else -----------

output "terraform_id_is_the_cluster_id" {
  value       = true
  description = "Always true, and it has a consequence worth checking for before you apply. This resource has no identity of its own — the provider sets its Terraform ID to the cluster's Resource ID verbatim, because what it manages is a property OF the cluster rather than a separate object. Only one of these is meaningful per cluster. Declaring a second one against the same cluster produces no error at plan; the two simply overwrite each other's key on every apply, and whichever ran last wins. If you find yourself wanting two, what you actually want is one, with the key changed."
}

output "destroy_reverts_to_microsoft_managed_keys" {
  value       = true
  description = "Always true, and it is not what \"destroy\" usually means. There is no delete API here: the provider's delete path sends an empty key-vault-properties block to the cluster, which reverts it to Microsoft-managed encryption. The provider's own source comment says so — it notes that delete \"should really be a 'Revert to Default'\". So the data stays encrypted and stays readable; what a destroy removes is your CONTROL of the key, silently and without an outage to signal it. If the requirement is that this cluster must never fall back to platform-managed keys, that requirement cannot be met by this resource's lifecycle and needs a policy or a management lock on the cluster."
}

output "key_vault_must_have_purge_protection_and_soft_delete" {
  value       = true
  description = "Always true, and it is enforced rather than advised. The provider reads the vault during create and refuses with \"must be configured for both Purge Protection and Soft Delete\" if either is off. The check lives in the provider's create path and not in its schema, so it needs credentials and a live vault: it cannot fire during `terraform validate`, and nothing offline will warn you. Set both on the vault before pointing a cluster at it — and note the refusal is a good thing, because without soft delete a deleted key would make the cluster's data permanently unreadable."
}

output "serializes_against_other_operations_on_the_same_cluster" {
  value       = true
  description = "Always true. Every operation here takes a named lock on the Kusto cluster for its whole duration, so it cannot run concurrently with any other provider operation on that cluster — including the cluster module's own updates. In a large apply this shows up as wall-clock time rather than as an error: the operations queue instead of failing. Worth knowing when a plan that touches the cluster and its key together takes longer than the sum of the parts suggests."
}

output "every_operation_is_an_update_to_the_cluster" {
  value       = true
  description = "Always true. Create, update and destroy are all cluster-update calls — this resource never creates or deletes anything of its own. Two things follow. The operations inherit the cluster's pace, which is why the timeouts are measured in tens of minutes rather than seconds. And the cluster's own Terraform state may show drift afterwards, because a property of the cluster changed without the cluster's own resource being in the plan."
}

output "refuses_a_cluster_that_already_has_a_key" {
  value       = true
  description = "Always true. On create the provider first reads the cluster and, if a customer-managed key is already configured on it — set through the portal, a script, or an earlier apply — refuses with an already-exists error rather than overwriting it. That is the safe behaviour, and the fix is to `terraform import` the existing configuration rather than to force it. Because the Terraform ID is the cluster's own Resource ID, the import address is simply the cluster ID."
}

output "key_version_is_ignored_on_the_managed_hsm_path" {
  value       = var.managed_hsm_key_id != null && var.key_version != null
  description = "True when a `key_version` has been supplied alongside a `managed_hsm_key_id`, in which case IT DOES NOTHING. On the managed-HSM path the provider derives the version from the key URI itself and never reads this field. The module does not refuse the combination — the provider accepts it, and refusing legal input would also block a destroy — so it is reported here instead. If you meant to pin a version on this path, put it in the URI: https://<hsm>.managedhsm.azure.net/keys/<key>/<version>."
}

output "key_rotation_is_automatic" {
  value       = local.key_rotation_is_automatic
  description = "True when no key version is pinned by either path — a null `key_version` on the Key Vault path, or a versionless key URI on the managed-HSM path — meaning the cluster follows the key's current version and a rotation in the vault takes effect without a Terraform change. False means a specific version is pinned, and every rotation then requires a configuration change that someone has to remember to make; until they do, the cluster keeps using the old key material. Unpinned is the better default for most callers; pin only where a control requires the exact version to be recorded in configuration."
}
