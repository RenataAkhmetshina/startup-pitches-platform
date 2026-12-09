# ADR-0003: k3s server + autoscaled agents; ALB → NodePort 30080 → Traefik

**Status:** accepted . **Variant:** cluster = k3s-on-autoscaled-vms, hpa_cpu_target = 70, traffic_pattern = steady

## Context
The app tier must run on Kubernetes across 2 zones behind the cloud LB, with pod and node
scaling. Budget $25, Learner Lab (no EKS role creation, EKS control plane $73/month).

## Decision
- 1 k3s server (`t3.small`, fixed IP 10.25.10.10, zone a) from a launch template.
- k3s agents in an ASG (`min 2`, `max 4`, both app subnets) from a launch template; they
  read the join token from SSM at boot and label themselves with their zone.
- `servicelb` disabled; k3s' Traefik runs as NodePort 30080 (2 replicas, spread by zone).
  The ALB target group = the ASG, health check `/readyz` through Traefik.
- Pod scaling: HPA at 70 % CPU, min 2 / max 8. Node scaling: ASG target tracking at 50 %
  average CPU (just below the 60 % CPU alarm) - a modest single policy for steady traffic.

## Alternatives considered
- 3 k3s servers (HA control plane, embedded etcd): +1 VM; the data plane keeps serving while
  the single server is down, so for the lab I accept the risk.
- AWS Load Balancer Controller (target-type ip): needs IAM roles for the controller.
- ServiceLB/hostPort 80: works, but NodePort keeps ports >1024 and the SG rule explicit.

## Consequences
- Control plane is a SPOF: no scheduling/scaling while it is down; running pods keep serving.
  Recovery = `terraform apply -replace=module.cluster.aws_instance.server` (agents rejoin).
- Extra hop (NodePort -> kube-proxy -> pod) and the client IP is in `X-Forwarded-For`.
- Scale-in terminates a node without a drain; graceful-node-shutdown (30 s) + PDB +
  2+ replicas limit the impact.
