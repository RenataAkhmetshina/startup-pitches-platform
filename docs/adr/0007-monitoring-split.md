# ADR-0007: CloudWatch for infrastructure + alarms, in-cluster Prometheus/Grafana for app & pods

**Status:** accepted . **Variant:** alert_cpu_pct = 60, alert_5xx_per_min = 10

## Decision
- CloudWatch: ALB metrics, EC2/ASG CPU, CloudWatch agent (memory, disk), custom PostgreSQL
  metrics (replicas, lag, connections, backup success), all 8 alarms -> SNS e-mail, the platform
  dashboard, and central logs (Fluent Bit -> `/.../app`, CloudWatch agent -> `/.../db`).
- Prometheus + Grafana in the cluster: app RED from `/metrics`, kube-state-metrics for pod
  restarts and HPA replicas.

## Alternatives considered
- Everything in CloudWatch (agent Prometheus scraping) - awkward on k3s, custom metrics cost.
- kube-prometheus-stack - > 1 GB RAM, does not fit t3.small nodes.

## Consequences
- Two places to look; alarms only in CloudWatch (one notification path).
- Prometheus data is ephemeral (emptyDir, 2 days).
