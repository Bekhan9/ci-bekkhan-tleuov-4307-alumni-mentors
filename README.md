# Alumni mentors
CSS4005 • Tleuov Bekhan • FastAPI and PostgreSQL

This repository extends the [course template](https://github.com/weeebdev-edu/css4005-final-project). Items describe mentors and attachments hold profile files. The infrastructure is intended for short, measured AWS sessions. Verify deployment results in a separate report.

~~~mermaid
flowchart TD
 A[HTTPS client] --> B[ALB in public A and B]
 B --> C[Private worker A]
 B --> D[Private worker B]
 C --> E[PostgreSQL primary A]
 D --> E
 E --> F[Standby B]
 C --> G[S3 items]
 D --> G
 E --> H[S3 backups]
 I[GitHub main] --> J[ECR]
 J --> C
 J --> D
~~~

For local use see [the original guide](docs/template.md). Set APP_NAME to Alumni mentors, set PASSWORD_MIN_LENGTH to 14 and replace every example credential before running Compose. Run pytest and ruff with Python 3.12. The network, database, identity, storage, cluster and monitoring modules live under terraform/modules. Copy terraform.tfvars.example to terraform.tfvars and supply your own values. The supplied network, tests and database access rules implement a specific course layout. Review them together before any reuse.

Use bash scripts/check.sh and bash scripts/preview.sh for preflight. Set up local AWS profiles as described in scripts/env.sh. prepare.sh writes SSM parameters and can import an ACM certificate. plan.sh saves an actual plan. Review it before a paid apply. After provisioning use db-check.sh, start.sh, monitor.sh and evidence.sh. Review docs/adr for limitations. Use an isolated account and synthetic data. The starter API allows unauthenticated writes. Do not keep it online after a demo.

The workflow validates pushes and PRs. Only trusted main releases may use the OIDC role when CLOUD_ENABLED is true. Disable it before teardown. Keep local state encrypted and backed up. A nonempty S3 bucket or ECR repository blocks removal until explicitly emptied. Review remaining snapshots, logs, SSM and imported certificates separately.
