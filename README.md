# Alumni Mentors

**Bekhan Tleuov · CSS4005 · AWS us-east-1**

Alumni Mentors is a FastAPI directory of alumni who can mentor students. PostgreSQL stores mentor profiles. Attachments live in a private S3 bucket. The API returns a short-lived signed link when a user requests a file.

## Architecture

```mermaid
flowchart TD
  Client[HTTPS client] --> LB[Application Load Balancer]
  LB --> S[NodePort service on EKS]
  S --> A[Pod in us-east-1a]
  S --> B[Pod in us-east-1b]
  A --> P[(PostgreSQL primary on EC2)]
  B --> P
  P -->|Streaming replication| R[(Standby on EC2)]
  A --> F[(S3 attachments)]
  B --> F
  P -->|Logical backups| D[(S3 backups)]
  GH[GitHub Actions] -->|OIDC| IAM[AWS deployment role]
  IAM --> ECR[Amazon ECR]
  ECR -->|Image pull| A
  ECR -->|Image pull| B
  Prom[Prometheus] -->|Scrape metrics| S
  Grafana --> Prom
  CW[CloudWatch alarms] --> SNS[Email via SNS]
```

This diagram shows the intended steady state. There are six subnets across two availability zones in VPC `10.173.0.0/16`. Public subnets serve the load balancer. Workers and database VMs use separate private subnets. The two S3 paths share one versioned bucket. PostgreSQL 16 runs directly on EC2 with encrypted EBS volumes.

| Setting | Lab value |
|---|---|
| Resource prefix | `ci-bekkhan-tleuov-4307` |
| Pod autoscaling | 2–8 replicas at 70% CPU |
| Worker group | 2 desired, 2–4 allowed |
| Recovery targets | RTO 1 hour, RPO 4 hours |
| Backups | Logical dumps scheduled every 2 hours, daily EBS policy, 14-day retention |
| Monthly budget | USD 15 with alerts at 50%, 80% and 100% |

## Deploy a fresh lab

Use a dedicated AWS account and synthetic data. This lab API allows unauthenticated writes. Deploy for short sessions and check costs. For local development see [the original application guide](docs/template.md).

1. Start from a clean checkout of the reviewed main branch. Install Python 3.12, Terraform, AWS CLI v2, GitHub CLI, Docker with Buildx, kubectl, Helm, jq and OpenSSL. The monitoring helper uses the macOS clipboard.
2. Configure the `cloud-terraform` profile in the separate AWS files under `~/.aws/cloud-final/` as specified in [scripts/env.sh](scripts/env.sh). Keep credentials outside the repository. Review the GitHub OIDC subject in [identity](terraform/modules/identity/main.tf) before using a different repository or owner.
3. For a first installation only, copy `terraform/environments/dev/terraform.tfvars.example` to `terraform.tfvars` in that directory. Set `app_name` to `Alumni mentors` and `resource_prefix` to `ci-bekkhan-tleuov-4307`. Check the other values against the assigned variant. Keep state, saved plans and private files on encrypted storage outside Git.
4. From the repository root, run the following steps individually. Preparation creates SSM parameters and can import a lab certificate. Review the AWS account, email, certificate and paid resources before applying.

```bash
bash scripts/check.sh
bash scripts/prepare.sh
bash scripts/plan.sh
terraform -chdir=terraform/environments/dev show platform.tfplan
```

After reviewing the saved plan, the following command provisions billable resources.

```bash
bash -c 'source scripts/env.sh && check_account && tf apply platform.tfplan'
```

Wait for both database instances to finish initialization. Check that one is writable and the other is streaming before starting the application. Stop if database checks fail. Use a fresh working directory without a stale `private/current-writer` override.

```bash
bash scripts/db-check.sh
bash scripts/start.sh
bash scripts/evidence.sh
bash scripts/monitor.sh
```

The monitoring helper forwards Grafana to localhost port 3300. For a controlled release, review the repository variables before running `bash scripts/github-vars.sh`. This enables cloud deployment. Confirm the SNS subscription by email.

## Verify the deployment

```bash
export KUBECONFIG="$PWD/private/config"
kubectl config current-context
kubectl get nodes -L topology.kubernetes.io/zone
kubectl -n mentors get pods -o wide
kubectl -n mentors get deployment,svc,hpa
```

Check the ALB hostname and request `/`, `/info`, `/healthz`, `/readyz` and `/api/items`. Compare the Git SHA from `/info` with the deployed commit. The readiness response checks both PostgreSQL and S3. The imported lab certificate uses `mentors.invalid`. Browsers warn because the issuer is self-signed and the name differs from the ALB hostname. For public use, point a domain you control to the ALB and install a trusted certificate covering that domain.

## Delivery and monitoring

The [workflow](.github/workflows/ci.yml) checks pushes and pull requests. It builds a Linux AMD64 image and runs Gitleaks and Trivy. The main branch can deploy when `CLOUD_ENABLED` is true. GitHub Actions assumes a role through OIDC, publishes the image to ECR, checks the image and waits for the EKS rollout. A skipped rollback is expected on a successful release.

Grafana shows request rate, latency, HTTP errors and replicas. CloudWatch monitors CPU, disk usage, server errors and unhealthy targets. See [architecture decisions](docs/adr) and [Kubernetes resources](kubernetes).

## What the drills showed

Measurements from 15 December 2026 apply to these tests only. Review scripts for account IDs, resource IDs and current database roles before reuse.

| Exercise | Observed result |
|---|---|
| k6 load test | 39,662 requests in six minutes, zero failed requests, client p95 of 201 ms. Replicas scaled from 2 to 8 and back to 2. |
| Pod deletion | A replacement was ready after 18 s. All 17 probes succeeded. |
| Worker drain | Both pods ran in the remaining zone. All 77 probes succeeded. This simulated removing one worker. |
| EC2 replacement | A new worker became ready and healthy behind the ALB after 142 s. All 214 probes succeeded. |
| Release rollback | The API reported the previous Git SHA. The following rolling update passed 41 of 41 probes. |
| Restore into a separate database | Both rows in public.items matched by SHA-256. Restore and verification took 1.551 s. |
| Manual database failover | A verified API write and read succeeded 57.1 s after the stop request. 23 of 30 probes failed during the test. All three tested rows survived. |

The measured failover met the one-hour recovery target in this test. The marker was already on the replica before promotion. This test alone cannot establish a worst-case RPO. After promotion the former primary stayed stopped and the new writer had no standby. Rebuild replication from the current writer before another failover. Never start the former writer as an independent primary.

## What I learned

- I fixed a missing Trivy release by pinning the action to a working commit.
- ECR could not scan the OCI index we pushed. Publishing a single-platform manifest solved the scan issue. For immutable tags I compared the pushed manifest digest with the ECR manifest digest.
- A healthy Kubernetes rollout did not guarantee that the pods were on different workers. Checking the node names exposed the placement issue.
- I measured service recovery with an API write followed by a read. A running database process alone could not show that the application had recovered.

## Rebuild and cleanup

Record evidence before teardown. Set the GitHub variable `CLOUD_ENABLED` to `false` and wait for active deployments to finish. Verify an independent backup of any data you need. The project bucket has versioning and force deletion disabled. Review all versions, delete markers and ECR images before any irreversible cleanup.

Use `bash scripts/plan.sh destroy` to generate a local `retire.tfplan`. Inspect every change in the correct account and workspace. Only after approval, apply that reviewed plan using the same environment and Terraform state. Check for remaining snapshots, volumes, public IPs, logs, SSM parameters and imported certificates separately. Preserve the evidence outside the resources being removed.

Time a full destroy and a fresh apply separately. Include database initialization, application deployment and a successful readiness check in the end-to-end measurement. The earlier 1,033-second measurement covered a partial rebuild only. Record full-cycle times in the report after performing the cycle. Remove billable resources after the final demonstration and retain proof.
