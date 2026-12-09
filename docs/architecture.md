# Architecture — Startup Pitches platform (`ci-renata-akhmetshina-8475`)

Region **us-east-1**, zones **us-east-1a / us-east-1b**, VPC **10.25.0.0/16**.

```mermaid
flowchart TB
  user([Internet user]) -->|HTTPS 443 / HTTP 80→301| alb

  subgraph vpc["VPC ci-renata-akhmetshina-8475-vpc  10.25.0.0/16"]
    subgraph za["us-east-1a"]
      subgraph pa["public-a 10.25.0.0/24"]
        alba["ALB node (zone a)"]
        nat["NAT instance t3.micro<br/>(egress for both zones)"]
      end
      subgraph aa["app-a 10.25.10.0/24"]
        srv["k3s server 10.25.10.10<br/>t3.small"]
        ag1["k3s agent (ASG)<br/>pods: app, Traefik"]
      end
      subgraph da["db-a 10.25.20.0/24  (NACL)"]
        pg1[("PostgreSQL 17 PRIMARY<br/>10.25.20.10 + EBS data disk")]
      end
    end
    subgraph zb["us-east-1b"]
      subgraph pb["public-b 10.25.1.0/24"]
        albb["ALB node (zone b)"]
      end
      subgraph ab["app-b 10.25.11.0/24"]
        ag2["k3s agent (ASG)<br/>pods: app, Traefik"]
      end
      subgraph db["db-b 10.25.21.0/24  (NACL)"]
        pg2[("PostgreSQL 17 REPLICA<br/>10.25.21.10 + EBS data disk")]
      end
    end
    alb["ALB ci-renata-akhmetshina-8475-alb<br/>public-a + public-b, ACM self-signed cert"]
    s3ep["S3 gateway endpoint"]
  end

  alb --- alba & albb
  alb -->|NodePort 30080, health /readyz| ag1 & ag2
  ag1 & ag2 & srv -->|5432 TLS, app_rw| pg1
  pg1 -. async streaming replication .-> pg2
  ag1 & ag2 & pg1 & pg2 -->|0.0.0.0/0| nat --> igw([Internet Gateway])
  pg1 -->|pg_dump every 30 min| s3ep
  ag1 & ag2 -->|attachments, presigned URLs| s3ep

  s3[("S3 ci-renata-akhmetshina-8475-files<br/>versioning · lifecycle · BPA · SSE<br/>items/ backups/ alb-logs/ vpc-flow-logs/")]
  ecr[("ECR …/pitches-app<br/>immutable SHA tags, scan on push")]
  ssm[("SSM Parameter Store<br/>SecureString secrets")]
  cw["CloudWatch<br/>dashboard · 8 alarms → SNS e-mail<br/>Logs /…/app  /…/db"]
  gh["GitHub Actions<br/>lint→test→build→scan→push→deploy"]

  s3ep --- s3
  srv & ag1 & ag2 -. pull .-> ecr
  srv & ag1 & ag2 & pg1 & pg2 -. boot-time secrets .-> ssm
  ag1 & ag2 & pg1 -. metrics/logs .-> cw
  gh -->|push image| ecr
  gh -->|kubectl via SSM port-forward| srv
```

## Request path
`client -> ALB:443 (TLS ends) -> target group (ASG agents) :30080 -> Traefik (NodePort) -> Ingress
-> Service pitches:80 -> pod :8000 -> PostgreSQL primary 10.25.20.10:5432 (TLS) / S3 (presigned URL)`

## Security-group chain
`0.0.0.0/0 ->80,443-> alb-sg ->30080-> node-sg ->5432-> db-sg`; `db-sg ->5432-> db-sg` (replication);
`node-sg, db-sg ->80,443-> nat-sg`. NACL on the db subnets: 5432 only from the app/db CIDRs,
explicit deny of 5432 from anywhere else, ephemeral replies only.
