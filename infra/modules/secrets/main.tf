# All credentials are generated here and stored as SSM Parameter Store SecureString
# (KMS key alias/aws/ssm). Learner Lab fallback for Secrets Manager, and it is free.
# Nothing is output in clear text. The values DO exist in the Terraform state, which is why
# the state lives in a private, encrypted, versioned S3 bucket (infra/bootstrap).
#
# Policy: min length 13, symbol required. tests/test_variant.py checks this file in CI.

variable "prefix" { type = string }
variable "ssm_prefix" { type = string }
variable "password_min_length" { type = number }

locals {
  # symbols that are safe in a URL (the app URL-encodes anyway), SQL literals and shells
  specials = "!#%*-_=+?"
}

resource "random_password" "db_admin" {
  length           = 24
  special          = true
  override_special = local.specials
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2
}

resource "random_password" "db_app_rw" {
  length           = 24
  special          = true
  override_special = local.specials
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2
}

resource "random_password" "db_app_ro" {
  length           = 24
  special          = true
  override_special = local.specials
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2
}

resource "random_password" "db_replication" {
  length           = 24
  special          = true
  override_special = local.specials
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2
}

resource "random_password" "grafana_admin" {
  length           = 20
  special          = true
  override_special = local.specials
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2
}

resource "random_password" "secret_key" {
  length           = 48 # app requires >= 32
  special          = true
  override_special = local.specials
  min_special      = 2
}

resource "random_password" "k3s_token" {
  length  = 48
  special = false
}

locals {
  param_names = [
    "db/admin_password", "db/app_rw_password", "db/app_ro_password", "db/replication_password",
    "app/secret_key", "k3s/token", "grafana/admin_password",
  ]
  params = {
    "db/admin_password"       = random_password.db_admin.result
    "db/app_rw_password"      = random_password.db_app_rw.result
    "db/app_ro_password"      = random_password.db_app_ro.result
    "db/replication_password" = random_password.db_replication.result
    "app/secret_key"          = random_password.secret_key.result
    "k3s/token"               = random_password.k3s_token.result
    "grafana/admin_password"  = random_password.grafana_admin.result
  }
}

resource "aws_ssm_parameter" "secret" {
  # iterate over a static list of names: for_each must not depend on sensitive values
  for_each    = toset(local.param_names)
  name        = "${var.ssm_prefix}/${each.key}"
  description = "${var.prefix} ${each.key} (managed by Terraform)"
  type        = "SecureString"
  value       = local.params[each.key]
  tier        = "Standard"
  lifecycle {
    # after a rotation (scripts/rotate-app-rw-password.sh) SSM holds the newer value;
    # Terraform must not put the old generated one back
    ignore_changes = [value]
  }
}

# Written by the k3s server at boot (admin kubeconfig). Terraform only owns its lifecycle
# so that `terraform destroy` removes it.
resource "aws_ssm_parameter" "kubeconfig" {
  name        = "${var.ssm_prefix}/k3s/kubeconfig"
  description = "${var.prefix} k3s admin kubeconfig (written by the server node)"
  type        = "SecureString"
  value       = "placeholder"
  tier        = "Standard"
  lifecycle {
    ignore_changes = [value]
  }
}

output "parameter_names" {
  value = { for k, p in aws_ssm_parameter.secret : k => p.name }
}
