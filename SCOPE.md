# SCOPE — `terraform-azurerm-kusto-cluster-customer-managed-key`

## Design intent

Links a Kusto (Azure Data Explorer) cluster to a customer-managed encryption key, so the cluster's data at rest is
encrypted under a key the caller controls rather than a platform-managed one. The keystone
`azurerm_kusto_cluster_customer_managed_key` is named `this`.

This does not change *whether* the data is encrypted — Kusto encrypts at rest either way. It changes **who holds the
key**, which is a governance and revocation question. The practical consequence is that a Key Vault or Managed HSM
joins the availability path of the cluster: revoke or delete the key and the data becomes unreadable.

One thing is notably simpler here than in the equivalent Service Bus module: `azurerm_kusto_cluster` has **no inline
customer-managed-key block**, so this separate resource is the only way to express the configuration. Nothing competes
with it and there is no perpetual diff to live with.

## In scope

- `azurerm_kusto_cluster_customer_managed_key` — a single keystone resource named `this`.

## Out of scope / consumed by id

- The Kusto cluster and its managed identity — owned by `terraform-azurerm-kusto-cluster`, consumed by `id`.
- The Key Vault and the key — owned by `terraform-azurerm-key-vault`, consumed as a vault ID plus a key name.
- A Managed HSM and its key — provisioned out of band and consumed as a versioned key ID.
- The user-assigned identity, when one is used — owned by `terraform-azurerm-user-assigned-identity`.
- **The grant that lets the identity read the key** — owned by `terraform-azurerm-role-assignments` (or a Key Vault
  access policy). It is a prerequisite, not something this module creates.

## Consumes

| Input | Type | Source module |
|---|---|---|
| `cluster_id` | `string` | `terraform-azurerm-kusto-cluster` → `id` |
| `key_vault_id` | `string` | `terraform-azurerm-key-vault` → `id` |
| `key_name` | `string` | the key's name |
| `key_version` | `string` | caller decision — leaving it null lets rotation happen without a Terraform change |
| `managed_hsm_key_id` | `string` | a Managed HSM key, provisioned out of band |
| `user_identity` | `string` | `terraform-azurerm-user-assigned-identity` → `id` |

## 🔑 Required Azure RBAC Roles / Permissions

Two audiences, and conflating them is the usual cause of a failed first apply.

The caller:

| Scope | Role / permission | Why |
|---|---|---|
| The Kusto cluster | `Contributor`, or a custom role with `Microsoft.Kusto/clusters/write` | The encryption configuration is a write against the cluster. |
| The key (or its vault) | **Key Vault Crypto Officer**, or rights to set an access policy | The caller must be able to *grant* the cluster access to the key. |

The identity that will read the key — the cluster's **system-assigned** identity by default, or `user_identity`:

| Scope | Role / permission | Why |
|---|---|---|
| The key | **Key Vault Crypto Service Encryption User**, or the `Get` / `Wrap Key` / `Unwrap Key` key permissions on an access-policy vault | ⚠️ A separate grant to a **different principal**, and the step most often missed. Without it the apply fails with a key-access error that reads like a wrong key ID. |

## Azure Prerequisites

- The **`Microsoft.Kusto`** and **`Microsoft.KeyVault`** resource providers registered on the subscription.
- An existing Kusto cluster **with a managed identity** — system-assigned unless `user_identity` is supplied. This
  module does not create or enable one.
- A Key Vault **with purge protection and soft delete enabled**, or a Managed HSM. 🔒 Both are *required*, not
  advisable: the provider reads the vault during create and refuses the apply if either is off. The check is in the
  provider's create path rather than its schema, so it needs credentials and cannot fire offline.
- An existing key of a type and size Kusto supports (RSA).
- The reading identity granted key access — see the permissions table above. Allow for role-assignment propagation.

## Emits

| Output | Description | Kind |
|---|---|---|
| `id` | The Resource ID of the encryption configuration | Passthrough |
| `cluster_id` | The Kusto cluster this key applies to | Passthrough |
| `uses_managed_hsm` | Whether the key lives in a Managed HSM (true) or in Key Vault (false) | Derived |
| `key_version_pinned` |  | Derived |
| `uses_system_assigned_identity` | Whether the cluster's system-assigned identity reads the key (true) or a supplied user-assigned identity does (false) | Derived |
| `terraform_id_is_the_cluster_id` | Always true, and it has a consequence worth checking for before you apply | Constant |
| `destroy_reverts_to_microsoft_managed_keys` | Always true, and it is not what "destroy" usually means | Constant |
| `key_vault_must_have_purge_protection_and_soft_delete` | Always true, and it is enforced rather than advised | Constant |
| `serializes_against_other_operations_on_the_same_cluster` | Always true | Constant |
| `every_operation_is_an_update_to_the_cluster` | Always true | Constant |
| `refuses_a_cluster_that_already_has_a_key` | Always true | Constant |
| `key_version_is_ignored_on_the_managed_hsm_path` | True when a `key_version` has been supplied alongside a `managed_hsm_key_id`, in which case IT DOES NOTHING | Derived |
| `key_rotation_is_automatic` | True when no key version is pinned by either path — a null `key_version` on the Key Vault path, or a versionless key URI on the managed-HSM path — meaning the cluster follows the key's current version and a rotation in the vault takes effect without a Terraform change | Passthrough |

The key reference is deliberately not re-emitted: Key Vault, not this module, is the source of truth for the key.

## Provider gotchas

- **`cluster_id` is force-new.** Changing it creates a new encryption configuration rather than moving the existing one.
- **Exactly one of `key_vault_id` or `managed_hsm_key_id` must be set.** Every field on this resource is marked optional
  in the schema, so *neither* being set is accepted at plan and fails at apply — this module rejects it at plan instead.
- **`key_name` is required with `key_vault_id`**, and `key_name` does not apply on the Managed HSM path (the HSM key
  ID carries the key name). Both rules are enforced at plan time, the second mirroring the provider's own
  requirement that `key_name` be accompanied by `key_vault_id`. `key_version` is a different case: the provider
  accepts it on the HSM path and simply never reads it, so this module reports the combination through an output
  rather than refusing it — refusing input the provider accepts would also block a `terraform destroy`.
- **The `id` this resource exports is the *cluster's* Resource ID**, not a distinct child ID. That surprises people
  reading state or writing an `import` block.
- **Leaving `key_version` null is the better default**: the cluster follows the key's current version, so a rotation
  inside Key Vault takes effect without a Terraform change.
- **The resource supports no `tags`** and has no name — it is a 1:1 configuration record for the cluster.
- Kusto cluster operations are slow; the provider's generous default timeouts are appropriate.

## Design decisions

- **The XOR is enforced at plan time even though the provider does not enforce it there.** A schema where every field is
  optional will accept an empty call and fail at apply, after work has begun. Catching it at plan is the whole value of
  typing the contract.
- **All three cross-field checks live on one variable (`key_vault_id`), reading the others one-directionally.** Terraform
  rejects validations that reference each other across variables, so splitting them would produce a cycle. This is the
  same pattern used by the authorization-rule modules elsewhere in this suite.
- **`key_version` is left null rather than defaulted to a version.** Pinning would turn every key rotation into a
  configuration change someone has to remember, and until they did the cluster would keep using old key material.
- **The custody posture is emitted as derived booleans** rather than by re-emitting the key reference, so a review can
  assert on HSM use, version pinning and identity choice without this module becoming a second source of truth for the
  key.
- Per this module suite's single-primary-resource convention, the keystone resource is named `this`. All argument and
  force-new facts are confirmed against the live provider schema.
