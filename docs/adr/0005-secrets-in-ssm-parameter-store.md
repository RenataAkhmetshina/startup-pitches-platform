# ADR-0005: Secrets in SSM Parameter Store (SecureString), delivered as files

**Status:** accepted

## Context
DB passwords (admin, app_rw, app_ro, replicator), SECRET_KEY, the k3s join token, the Grafana
password and the kubeconfig must live in a cloud secret manager and reach VMs/pods without
appearing in git, user data, images or Terraform outputs.

## Decision
- `random_password` (24 chars, >=2 upper/lower/digit/symbol -> satisfies min length 13 + symbol)
  -> `aws_ssm_parameter` type SecureString (KMS `alias/aws/ssm`) under `/ci-renata-akhmetshina-8475/`.
- VMs read them at boot with the instance role and write `0400` files (k3s token) or keep them
  only in process memory (DB bootstrap via psql `\getenv`).
- Pods: `scripts/deploy.sh` builds the Kubernetes Secret from SSM at deploy time; the pod mounts
  it read-only (`DB_PASSWORD_FILE`, `SECRET_KEY_FILE`).

## Alternatives considered
- Secrets Manager: built-in rotation, but $0.40/secret/month (~$3) and may be blocked in the lab.
- External Secrets Operator / Secrets Store CSI: cleaner for pods, needs IRSA-like identity.

## Consequences
- Free (standard tier). No automatic rotation -> scripted rotation (`rotate-app-rw-password.sh`).
- The values are in the Terraform state -> state in a private, versioned, encrypted, TLS-only
  S3 bucket; never committed.
