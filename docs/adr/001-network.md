# ADR 001 • Network and availability
Proposed for the AWS demonstration in us-east-1. A single VPC (10.173.0.0/16) spans two zones.

| Tier | us-east-1a | us-east-1b | Default route |
|---|---|---|---|
| Public | 10.173.1.0/24 | 10.173.2.0/24 | Internet gateway |
| Application | 10.173.11.0/24 | 10.173.12.0/24 | NAT A |
| Database | 10.173.21.0/24 | 10.173.22.0/24 | NAT A |

One NAT gateway in public A reduces fixed charges. Zone B may incur cross-zone charges and loses internet egress if A fails. New image pulls and external API calls can fail. For independent egress, use a NAT gateway per zone and zone-specific private routes. The app node drain exercise alone cannot establish resilience to a full AZ outage.

The future ALB accepts TCP 80 and 443. Configure HTTP redirection to HTTPS and instance targets on NodePort 30080. Attach the app SG to workers alongside cluster-specific rules. Only app clients and the database pair (replication) may initiate PostgreSQL connections on TCP 5432. The DB ACL blocks other SQL sources before allowing ephemeral replies. Restrict replication by host and role in pg_hba.conf.

After deployment capture route tables and SGs, check that neither DB VM has a public address, verify TCP 5432 fails from a public-tier test VM and succeeds from the app tier. Record the actual node drain and DB promotion separately. Remove demo resources after collecting evidence.
