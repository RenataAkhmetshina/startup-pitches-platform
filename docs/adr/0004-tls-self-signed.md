# ADR-0004: HTTPS on the ALB with a self-signed certificate imported into ACM

**Status:** accepted

## Context
HTTPS is required. I have no domain name in the lab, and ACM only issues public certificates
for domains I can validate.

## Decision
Terraform generates an RSA-2048 key and a self-signed certificate (`tls` provider, CN = ALB DNS
name, 90 days) and imports it into ACM. Listener 443 uses `ELBSecurityPolicy-TLS13-1-2-2021-06`;
listener 80 only redirects to 443. TLS ends at the ALB; ALB -> nodes is HTTP inside the VPC;
app -> PostgreSQL uses `sslmode=require`.

## Alternatives considered
- ACM public certificate + Route 53 domain - the right production answer (~$12/year domain).
- Let's Encrypt - needs a domain too.
- HTTP only - fails the requirement.

## Consequences
- Browsers show "Not secure / NET::ERR_CERT_AUTHORITY_INVALID"; `curl -k` in scripts.
- The private key is in the Terraform state (encrypted, private S3 bucket).
- With a domain: `aws_acm_certificate` with DNS validation, the warning disappears, auto-renewal.
