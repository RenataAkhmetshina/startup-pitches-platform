# Startup Pitches - production-grade platform on AWS

> CSS4005 Cloud Infrastructure Construction, final project . **Renata Akhmetshina S23070342**
> Repository: https://github.com/RenataAkhmetshina/startup-pitches-platform
> Resource prefix `ci-renata-akhmetshina-8475` . AWS us-east-1 (Learner Lab) . built from the
> course template [weeebdev-edu/css4005-final-project](https://github.com/weeebdev-edu/css4005-final-project)

A small FastAPI service where founders store **startup pitches** (title + pitch text + a pitch-deck
attachment). A platform around it:
a 3-tier VPC over two zones, a self-managed k3s cluster on autoscaled VMs, a self-hosted
PostgreSQL primary/replica, S3 with presigned downloads, secrets in SSM, CloudWatch +
Prometheus/Grafana monitoring, and a GitHub Actions pipeline with security gates - all
rebuilt from code with one `terraform apply`.

Full diagram with all CIDRs: **[docs/architecture.md](docs/architecture.md)** (Mermaid, renders on GitHub).

```
internet ─HTTPS─▶ ALB (2 AZ, ACM cert) ─30080─▶ k3s agents (ASG, 2 AZ) ─▶ Traefik ─▶ app pods (HPA 70 %)
                                                     │                                 │
                                   NAT instance ◀────┘                  TLS 5432 ──────┤
                                                                                       ▼
                               S3 (versioned, lifecycle, BPA) ◀─ pg_dump ─ PostgreSQL 17 primary (a) ══▶ replica (b)
```

## My variant

| Field | Value | Where it is applied |
|---|---|---|
| theme | Startup pitches | `APP_NAME="Startup Pitches"` in `k8s/app/10-configmap.yaml`, DB `pitches`, `db/sql/02_schema.sql` |
| resource_prefix | `ci-renata-akhmetshina-8475` | every name + `Project` tag (`infra/versions.tf` default_tags) |
| vpc_cidr | `10.25.0.0/16` | `infra/main.tf` locals -> 6 subnets `10.25.{0,1,10,11,20,21}.0/24` |
| traffic_pattern | steady | one target-tracking policy (ASG 50 % CPU) + HPA, steady k6 test `scripts/loadtest.js` |
| rpo / rto | 1 h / 30 min | pg_dump every 30 min + hourly snapshots + streaming replica; drills `scripts/db-*.sh` |
| monthly_budget_usd | 25 | NAT instance instead of NAT GW, t3 sizes, `aws_budgets_budget` (real account) |
| db_engine | postgresql | PostgreSQL 17 on Ubuntu 24.04 VMs (`infra/templates/postgres.sh`) |
| clickhouse_required | no | `CLICKHOUSE_URL` not set |
| cluster | k3s-on-autoscaled-vms | `infra/modules/cluster` (server + agent ASG) |
| hpa_cpu_target | 70 | `k8s/app/50-hpa.yaml` |
| password policy | min 13, symbol yes | credcheck in PostgreSQL, `PASSWORD_MIN_LENGTH=13`, `tests/test_variant.py` |
| alert_cpu_pct / alert_5xx_per_min | 60 / 10 | `infra/modules/monitoring/main.tf` |
| backup_retention_days | 7 | S3 lifecycle, snapshot cleanup, log retention |

## Repository layout

```
app/                 FastAPI service (+ presigned downloads, variant password policy, ALB trace id)
tests/               pytest incl. variant tests (policy, HPA target, Terraform password settings)
db/sql/              roles (admin / app_rw / app_ro / replicator) and schema, run at DB bootstrap
infra/
  bootstrap/         S3 bucket for the Terraform state (run once)
  modules/           network , security , nat , secrets , storage , registry , database ,
                     cluster , alb , logging , monitoring
  templates/         startup scripts: common, k3s server/agent, PostgreSQL, NAT
  terraform.tfvars   my variant (no secrets)
k8s/
  app/               namespace (PSA restricted), ConfigMap, Deployment, Service, Ingress, HPA, PDB, NetworkPolicy
  system/            Traefik as NodePort 30080
  monitoring/        Prometheus, kube-state-metrics, Grafana (+dashboard JSON), Fluent Bit -> CloudWatch
scripts/             deploy, rollback, tunnel, drills, restore, rotation, teardown
docs/                architecture, ADRs, IAM least-privilege policies, runbook, evidence/
.github/workflows/   ci.yml (gitleaks -> lint/test -> IaC -> build -> Trivy -> ECR -> deploy), rollback.yml
```

## Deploy from scratch

```bash
# 0. tools: terraform >= 1.10, aws CLI v2 + Session Manager plugin, kubectl, jq, gh, k6
# 1. Learner Lab credentials in ~/.aws/credentials, then:
terraform -chdir=infra/bootstrap init && terraform -chdir=infra/bootstrap apply   
terraform -chdir=infra init && terraform -chdir=infra apply                       
# 2. CI secrets + first deploy
scripts/update-gh-lab-creds.sh && git push            # or Actions -> ci -> Run workflow
# 3. use it
terraform -chdir=infra output app_url
scripts/k8s-tunnel.sh && export KUBECONFIG=~/.kube/pitches.yaml && kubectl -n pitches get pods -o wide
```

Teardown: `scripts/teardown.sh` (add `--all` to remove the state bucket too).

## Local development
`cp .env.example .env && docker compose up --build` -> http://localhost:8000 (see the template docs below).

## What I learned
- **Read the boot log first.** My hardest problem (no internet on private servers) was an
  out-of-memory kill of `dnf` on a t3.nano NAT instance - visible only in its boot log.
- **Learner Lab limits are real constraints.** SCPs blocked S3 object-lock reads, ASG instance
  refresh and Tag Editor; I worked around them in code instead of clicking in the console.
- **Always read `terraform plan`.** A launch-template change silently replaced my k3s server;
  `lifecycle { ignore_changes }` on fixed-IP servers fixed it.
- **Self-hosting a database means owning everything RDS hides:** backups, restore tests,
  failover, password policy, monitoring.
- **Measure, don't assume.** Probes during the rolling update, zone drill and failover gave real
  numbers (0 errors / 0 failed / 34 s RTO) instead of "should work".
- **Next time:** Patroni (or RDS) for automatic failover, a real domain for a trusted TLS
  certificate, and a separate identity per pod instead of the shared node role.

---
<details><summary>Original template documentation (endpoints, env vars)</summary>

| Variable | Meaning |
|---|---|
| `SECRET_KEY(_FILE)` | >= 32 chars, app refuses to start otherwise |
| `DB_URL`, `DB_PASSWORD(_FILE)` | `postgresql+psycopg://app_rw:${DB_PASSWORD}@host:5432/pitches` |
| `STORAGE_BACKEND`, `BUCKET` | `s3` + bucket name in the cloud |
| `PRESIGN_EXPIRY_SECONDS` | lifetime of attachment download URLs (default 300) |
| `PASSWORD_MIN_LENGTH`, `PASSWORD_REQUIRE_SYMBOL` | checker policy (13, yes) |

| Endpoint | |
|---|---|
| `GET /healthz`, `GET /readyz` | liveness / readiness (DB + S3) |
| `GET /metrics` | Prometheus metrics |
| `GET/POST /api/items`, `GET/PUT/DELETE /api/items/{id}` | pitches CRUD |
| `POST /api/items/{id}/attachment` | upload a pitch deck |
| `GET /api/items/{id}/attachment-url` | presigned S3 URL (expires) |
| `GET /api/items/{id}/attachment` | 307 redirect to the presigned URL |
| `POST /api/admin/check-password` | password policy check |
</details>
