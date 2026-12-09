# Runbook - ci-renata-akhmetshina-8475

## Every Learner Lab session
1. Start Lab -> wait for the green dot -> AWS Details -> AWS CLI: Show -> copy into `~/.aws/credentials`.
2. `aws sts get-caller-identity` (check it works).
3. `scripts/update-gh-lab-creds.sh` (GitHub Actions secrets for CI).
4. Instances that were stopped at the end of the last session start again by themselves; give
   them ~3 minutes. If the platform was destroyed: `terraform -chdir=infra apply` (~12–15 min),
   then re-run the `ci` workflow (Actions -> ci -> Run workflow) to deploy.
5. `scripts/k8s-tunnel.sh && export KUBECONFIG=~/.kube/pitches.yaml && kubectl get nodes`

## Access without SSH
- Shell on any VM: `aws ssm start-session --target <instance-id>` (or EC2 console -> Connect -> Session Manager).
- Kubernetes API: `scripts/k8s-tunnel.sh && export KUBECONFIG=~/.kube/pitches.yaml`
  (the SSM tunnel closes after ~20 min idle - just run it again).
- Grafana: `kubectl -n monitoring port-forward svc/grafana 3000:3000` -> http://localhost:3000
  (user `admin`, password: `aws ssm get-parameter --with-decryption --name /ci-renata-akhmetshina-8475/grafana/admin_password --query Parameter.Value --output text`).
- Prometheus: `kubectl -n monitoring port-forward svc/prometheus 9090:9090`.

## Deploy / rollback
- Deploy = merge to `main` (CI) or `scripts/deploy.sh <git-sha>`.
- Rollback = Actions -> rollback -> Run workflow (empty = previous revision, or a SHA), or
  `scripts/rollback.sh [sha]`.

## Drills (each prints a summary for the report)
| Drill | Command |
|---|---|
| network isolation | `scripts/network-test.sh` |
| presigned URL | `scripts/presign-demo.sh` |
| self-healing (pod + node) | `scripts/self-healing-drill.sh` |
| zone failure | `scripts/zone-drill.sh us-east-1b` |
| restore test | `scripts/db-restore-test.sh` |
| DB failover | `scripts/db-failover.sh` (do it last, see below) |
| load test | `k6 run -e BASE_URL=https://<alb> scripts/loadtest.js` |
| alert fire/resolve | `kubectl -n pitches scale deploy/pitches --replicas=0` + `hey -z 2m -c 5 https://<alb>/` -> 5xx alarm; scale back to 2 -> OK |
| password rotation | `scripts/rotate-app-rw-password.sh` |

## After the failover drill
The replica (zone b) is now the primary, the old primary is stopped and stale.
Option A (end of project): leave it, collect evidence, `scripts/teardown.sh`.
Option B (restore the normal layout):
1. `scripts/db-restore-test.sh replica` - proves the newest backup is good.
2. Take a fresh dump on the new primary: `aws ssm start-session --target <replica-id>` ->
   `sudo systemctl start pg-backup.service`.
3. Rebuild both DB servers with new disks:
   `terraform -chdir=infra apply -replace='module.database.aws_ebs_volume.data["primary"]' -replace='module.database.aws_instance.db["primary"]' -replace='module.database.aws_ebs_volume.data["replica"]' -replace='module.database.aws_instance.db["replica"]'`
4. Restore the dump into `pitches` on the new primary (`pg_restore --clean --if-exists --no-owner --role=admin -d pitches`).
5. `kubectl -n pitches delete configmap pitches-db && scripts/deploy.sh <current-sha>` (recreates it pointing at 10.25.20.10).

## Rotation plan for `app_rw` (no downtime)
Implemented (stretch): `scripts/rotate-app-rw-password.sh` - new value -> SSM -> Kubernetes
Secret -> `ALTER ROLE` (value read from SSM on the DB server, never on a command line) ->
rolling restart. Open pooled connections stay authenticated, readiness gates the new pods.
Fully zero-downtime design for production: a NOLOGIN group role `app_rw` that owns the grants
plus two login roles `app_rw_blue` / `app_rw_green` (members). Rotate the inactive one, switch
the Secret + DB_URL user, rolling restart, then `ALTER ROLE <old> NOLOGIN`. Both credentials are
valid during the switch, so no request can fail on authentication.

## Learner Lab session ends while drills run
Instances stop, the ALB stays. Next session: they start again, k3s/PostgreSQL come up by
systemd; the replica reconnects through its replication slot. In the meantime, `k3s-node-gc.timer` should remove the dead Node object within 5 minutes.
On 9 Dec it did not (the NotReady nodes stayed); I removed them with
`kubectl delete node <name>` and rebalanced pods with `kubectl -n pitches rollout restart deploy/pitches`.
