# ADR-0006: CI credentials and cluster access from GitHub Actions

**Status:** accepted (Learner Lab limitation)

## Context
CI must push to ECR and deploy to a cluster whose API (6443) is private. The best practice is
GitHub OIDC -> an IAM role with a short-lived session. Learner Lab forbids creating IAM roles
and OIDC providers.

## Decision
- The lab's temporary credentials (access key + secret + session token, valid one session)
  are GitHub Actions secrets, refreshed with `scripts/update-gh-lab-creds.sh` each session.
- `kubectl` reaches the API through an SSM Session Manager port-forward to the k3s server
  (`scripts/k8s-tunnel.sh`); the kubeconfig comes from SSM. No public API, no SSH, no VPN.

## Alternatives considered
- Self-hosted runner on an instance with LabInstanceProfile: no keys in GitHub, but a public
  repo + self-hosted runner lets forked PRs run code on my infrastructure.
- Public k3s API with an IP allow-list: GitHub runner IPs change constantly.

## Consequences
- If I forget to refresh the secrets, `build`/`deploy` fail (secret scan, tests, IaC and image
  scan still run on every push/PR).
- Real account: `aws_iam_openid_connect_provider` + role trusted for
  `repo:<me>/<repo>:ref:refs/heads/main` (policy in docs/iam/ci-role.json).
