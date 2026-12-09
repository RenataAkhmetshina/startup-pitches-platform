# ADR-0001: One NAT instance instead of NAT Gateways

**Status:** accepted · **Variant:** monthly_budget_usd = 25

## Context
The app and db tiers are private and need outbound internet (apt, k3s install, ECR, SSM,
CloudWatch). A NAT Gateway costs about $0.045/h + $0.045/GB = ~$33/month *each*; two (one per
zone) would be ~$66/month, far above my $25 cap.

## Decision
One `t3.micro` NAT instance (Amazon Linux 2023, nftables masquerade, `source_dest_check = false`)
in `public-a`, used by the private route tables of both zones. S3 traffic (backups, ECR layers,
ALB logs) bypasses it through a free S3 gateway endpoint.

## Alternatives considered
- 2 NAT Gateways (HA, managed) – ~$66/month, rejected on cost.
- 1 NAT Gateway – ~$33/month, still over budget.
- Public IPs on every node – breaks the "private tiers" requirement.

## Consequences
- ~$7.6/month + $3.6 for its public IPv4.
- **Single point of failure for egress** and a zone dependency on us-east-1a: if zone a fails,
  private hosts lose *outbound* internet. Serving traffic is not affected (ALB → nodes is inside
  the VPC), already-pulled images keep running. Recovery: `terraform apply` recreates it.
- I patch it myself (dnf-automatic security updates).
- In a real account with budget: NAT Gateway per zone, plus VPC interface endpoints for ECR/SSM.
