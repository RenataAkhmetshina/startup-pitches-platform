# Least-privilege IAM design (what I would use instead of LabRole)

AWS Academy Learner Lab does not allow creating IAM roles, so every instance uses
`LabInstanceProfile` (role `LabRole`, very broad) and CI uses the lab's temporary keys.
These are the policies I would attach in a real account. (`ACCOUNT_ID` is a placeholder).

| Role | Used by | Can do | Cannot do |
|---|---|---|---|
| `ci-renata-akhmetshina-8475-k3s-node` ([json](k3s-node-role.json)) + AWS managed `AmazonSSMManagedInstanceCore` | k3s server + agents (and therefore the pods through IMDS) | read its own 5 SSM parameters, write the kubeconfig parameter, pull only the app image, read/write only `items/*` in the bucket, write logs to `/.../app`, put CWAgent metrics | read DB admin/replication passwords, touch backups, other buckets/repos, change infrastructure |
| `ci-renata-akhmetshina-8475-db` ([json](db-server-role.json)) + `AmazonSSMManagedInstanceCore` | PostgreSQL primary + replica | read the 4 DB secrets, `bootstrap/sql/*`, read/write `backups/postgres/*`, snapshot volumes tagged with the project, delete only snapshots it created, put metrics in its namespace, logs to `/.../db` | read app secret / attachments, delete volumes, pull images |
| `ci-renata-akhmetshina-8475-nat` | NAT instance | `AmazonSSMManagedInstanceCore` only (Session Manager) | everything else |
| `ci-renata-akhmetshina-8475-ci` ([json](ci-role.json), trust [json](ci-role-trust-github-oidc.json)) | GitHub Actions via OIDC, only the `production` environment of my repo | push to its ECR repo, read deploy secrets, port-forward only to the k3s server | create/delete infrastructure, SSH, other instances |

Gap in the lab: all pods share the node role through IMDS (hop limit 2). A real cluster would
give pods their own identity (EKS Pod Identity / IRSA, or a credential-vending sidecar) so the
app role and the Fluent Bit role are separate.
