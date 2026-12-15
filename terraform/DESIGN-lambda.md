# Lambda Variant: Architecture, Design Decisions and Estimated AWS Costs

A second way to run the `k8s-event-api` FastAPI service: on AWS Lambda behind
API Gateway, instead of ECS Fargate behind an ALB. The database, DNS, secrets
and delivery model stay as in the [ECS design](DESIGN.md).

**Status: trial deployed and verified on 2026-12-15, then destroyed.** The app
changes (section 1) and a standalone Terraform root, `terraform/lambda/`, exist;
the toggles that would let one root run ECS and Lambda side by side (section 7,
slice 3) do not. Section 9 has the trial results. Prices were checked on
2026-12-15 with the AWS Price List API (`us-east-1`).

## 1. Architecture

![Lambda architecture diagram](docs/architecture-lambda.svg)

Request path: Client → Route 53 → API Gateway HTTP API (custom domain, TLS) →
Lambda alias `live` → Lambda Web Adapter → uvicorn/FastAPI inside the function →
Hyperplane ENI in a private subnet → (optional RDS Proxy) → RDS PostgreSQL
primary on port 5432.

| Layer | ECS design (today) | Lambda variant | Terraform |
|---|---|---|---|
| DNS and TLS | Route 53 alias to the ALB; ACM on the ALB | Route 53 alias to the API Gateway custom domain; the same ACM certificates (regional, `us-east-1`) on the domain | `modules/dns` (target made generic), new `modules/api_gateway` |
| Edge | ALB, HTTPS 443, HTTP redirect | API Gateway HTTP API, `$default` route, payload format 2.0, default `execute-api` endpoint disabled | new `modules/api_gateway` |
| Compute | Fargate, 2 to 6 tasks, CPU autoscaling | One Lambda function, container image, `arm64`, 512 MB, timeout 15 s, reserved concurrency as the scaling cap | new `modules/lambda` |
| Network | Public subnets (ALB, NAT), private subnets (tasks, DB), one NAT gateway | Private subnets only are used; `enable_nat_gateway = false`; one interface endpoint for Secrets Manager per AZ | `modules/vpc` (existing toggle) |
| Image | ECR, `linux/amd64` | Same ECR repository, `linux/arm64`, plus the Lambda Web Adapter extension | `modules/ecr` |
| Database | RDS PostgreSQL 17, Multi-AZ primary + read replica | Unchanged. RDS Proxy optional (production profile) | `modules/rds` |
| Secrets | ECS injects `DB_PASSWORD` from Secrets Manager at task start | The app reads the same secret once per cold start through the VPC endpoint | `modules/rds`, `modules/lambda` |
| Monitoring | 10 alarms on ALB, ECS and RDS; Route 53 check on `/db-check` | API Gateway, Lambda and RDS alarms; the same Route 53 check | `modules/monitoring` |
| Delivery | Build, push, apply, wait for ECS, smoke test | Build, push, apply (new version, alias moves), smoke test | `.github/workflows/deploy.yml`, `bootstrap/` |

### What changes in the application

The aim is the same image and the same code for ECS and Lambda. Three changes are
needed; none of them changes an API response.

| # | Change | Why |
|---|---|---|
| 1 | Add one line to the Dockerfile: `COPY --from=public.ecr.aws/awsguru/aws-lambda-adapter:1.1.0 /lambda-adapter /opt/extensions/lambda-adapter` | The [Lambda Web Adapter](https://github.com/awslabs/aws-lambda-web-adapter) (v1.1.0, released 2026-09-18) turns Lambda events into HTTP requests to uvicorn on port 8000, so FastAPI runs unchanged. It is a Lambda extension: outside Lambda (ECS, Docker Compose) nothing starts it, so the same image keeps working there. Pin the version; do not use `latest` |
| 2 | Read the password from Secrets Manager when `DB_SECRET_ARN` is set and `DB_PASSWORD` is not (`boto3`, once per cold start, cached for the life of the execution environment) | Lambda cannot inject a Secrets Manager value into an environment variable the way ECS `secrets` does. A plain environment variable would expose the password to anyone with `lambda:GetFunctionConfiguration` |
| 3 | Serialise `init_db()` with `pg_advisory_xact_lock` inside the same transaction as `CREATE TABLE IF NOT EXISTS` | On ECS two tasks start; on Lambda a traffic burst starts many execution environments at once, and each runs the startup hook. Concurrent `CREATE TABLE IF NOT EXISTS` on the same table can fail in PostgreSQL with a unique violation on the catalog. The lock makes the race harmless and costs one round trip per cold start |

Environment variables of the function:

| Variable | Value | Why |
|---|---|---|
| `AWS_LWA_PORT` | `8000` | The port uvicorn listens on (the adapter defaults to 8080) |
| `AWS_LWA_READINESS_CHECK_PATH` | `/health` | Never `/db-check`: a database blip would then fail every cold start |
| `AWS_LWA_PASS_THROUGH_PATH` | `/_lwa/passthrough` | **Required.** The adapter's default is `/events`, which is a real route here: any non-HTTP invocation (a console test event, a future SQS trigger) would be POSTed into `POST /events` and could insert rows |
| `DB_HOST`, `DB_READ_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER` | as on ECS (`DB_HOST` = RDS Proxy endpoint when the proxy is on) | Unchanged contract |
| `DB_SECRET_ARN` | ARN of the Terraform-owned DB secret | Change 2 |
| `APP_ENV`, `APP_VERSION` | as on ECS | Unchanged |

## 2. How the requirements are met

| Requirement | ECS design | Lambda variant |
|---|---|---|
| Containerised FastAPI on AWS | Fargate service | Lambda container image built from the same Dockerfile |
| High availability across AZs | One task per AZ | Lambda runs in both private subnets; AWS spreads execution environments across them |
| PostgreSQL in private subnets | Yes | Unchanged |
| Multi-AZ with failover, 1 write + 1 read | Yes | Unchanged |
| Secrets not in code | ECS `secrets` block | Secrets Manager read at cold start, never in an environment variable |
| Least privilege | Scoped execution role | Scoped Lambda role: read one secret, write one log group, ENI management for VPC access |
| HTTPS | TLS on the ALB | TLS on the API Gateway custom domain, same certificates |
| Observability | Logs, 10 alarms | Logs, alarms for API Gateway, Lambda and RDS (section 4) |

## 3. Design decisions

### Edge and compute

| Decision | Why | Trade-off |
|---|---|---|
| API Gateway **HTTP API**, not REST API, not a Function URL | Custom domain with the existing ACM certificate, throttling, access logs; $1.00 per million requests against $3.50 for REST. A Function URL has no custom domain without CloudFront | No WAF on HTTP APIs (REST API or CloudFront would be needed); 30 s integration timeout |
| Disable the default `execute-api` endpoint | Clients can only reach the API through the domain, so throttling and logs cover all traffic | Testing before DNS cutover uses a temporary second stage or a `curl --resolve` to the domain |
| Lambda Web Adapter, not Mangum | No code change in the routes and the same image for ECS and Lambda. Mangum would need a handler module and a second entry point | One extra binary in the image (pinned) |
| Container image, not a zip | Reuses ECR, the Dockerfile and the CI build; no 250 MB unzipped limit to watch | Cold start of a container image is usually somewhat slower than a small zip; measure before deciding on provisioned concurrency |
| `arm64` (Graviton) | Lambda compute on ARM costs $0.0000133334 per GB-second against $0.0000166667 on x86 (20 % less). `psycopg2-binary` publishes `aarch64` wheels | CI must build `linux/arm64` (an ARM runner or QEMU). A wrong platform fails with `exec format error`, as on ECS |
| 512 MB, timeout 15 s | Lambda CPU scales with memory; 512 MB is a starting value. 15 s stays below the 30 s API Gateway limit, so the function, not the gateway, ends a slow request | Tune with Lambda Power Tuning on real traffic |
| Alias `live`; API Gateway invokes the alias | Every deploy publishes a numbered version; rollback moves the alias back to the previous version in seconds | A rollback outside Terraform is drift until the next apply sets `image_tag` back |
| **Reserved concurrency** (start: 20) | This is the scaling cap that protects the database. Each execution environment serves one request at a time and opens one connection per request, so concurrency ≈ peak DB connections. `db.t4g.micro` allows only on the order of 100 connections (check with `SHOW max_connections;`) | Requests above the cap get 429 from API Gateway / throttles from Lambda; an alarm covers it. In the trial account the whole account limit is 10 concurrent executions, so nothing can be reserved (`lambda_reserved_concurrency = -1`) and the account limit is the cap. Request a quota increase before production |
| No provisioned concurrency by default | It is billed around the clock and removes most of the cost advantage at low traffic | First request after idle pays the cold start. Add 1 to 2 provisioned environments if latency SLOs require it |

### Network and secrets

| Decision | Why | Trade-off |
|---|---|---|
| No NAT gateway (`enable_nat_gateway = false`) | The function needs only the database and Secrets Manager. Logs and the image pull do not pass through the VPC: the Lambda service ships logs and pulls the image | Any future call to another AWS API or the internet needs another VPC endpoint or the NAT back |
| Interface endpoint for Secrets Manager in both AZs | Keeps the "no plaintext password in configuration" property of the ECS design without a NAT | $14.60/month. Dev-lite may put the password in an encrypted environment variable instead (section 5) |
| Security groups: Lambda SG → DB SG (or Proxy SG) :5432; Lambda SG → endpoint SG :443 | Same tier-to-tier model as ECS | The DB module's `allowed_security_group_ids` gets the Lambda SG |
| RDS Proxy optional (`enable_rds_proxy`) | It pools connections when concurrency grows or deploys cause connection bursts, and speeds up failover for clients | $21.90/month (2 vCPU × $0.015/h). Below a reserved concurrency of about 20, the cap alone is enough |
| Keep the RDS read replica | Unchanged requirement | As on ECS, the app does not yet send reads to `DB_READ_HOST` |

| From | To | Port |
|---|---|---|
| API Gateway (AWS-managed) | Lambda (invoke permission on the alias, not a network rule) | — |
| Lambda SG | DB SG, or Proxy SG when enabled | 5432 |
| Proxy SG | DB SG | 5432 |
| Lambda SG | Secrets Manager endpoint SG | 443 |

### Delivery

| Decision | Why | Trade-off |
|---|---|---|
| Same pipeline shape: build, push, `terraform apply -var image_tag=<sha>`, smoke test | Terraform owns the function, the version and the alias, so there is one source of truth | Each deploy is a Terraform apply (about one minute), not a quick `update-function-code` |
| Replace "wait for ECS stable" with `aws lambda wait function-updated` and a check that alias `live` points to the new version | The ECS waiter does not apply | None |
| Bootstrap: the apply role gets `lambda:*` and `apigateway:*` on resources named after the app, `ec2:*VpcEndpoint*`, and `iam:PassRole` for the Lambda role; the plan role gets the matching read actions | The bootstrap roles only allow the services in the stack today (see DESIGN.md, "Delivery") | One bootstrap apply before the first Lambda deploy |

## 4. Monitoring and alerting

The Route 53 check on `/db-check` and the two RDS alarms stay. The ALB and ECS
alarms are replaced:

| Alarm | Signal | Fires when |
|---|---|---|
| `api-5xx` | `AWS/ApiGateway` `5xx` (by `ApiId`) | ≥ 10 in 5 min |
| `lambda-errors` | `AWS/Lambda` `Errors` (alias `live`) | ≥ 5 in 5 min (timeouts, crashes, init failures) |
| `lambda-throttles` | `AWS/Lambda` `Throttles` | ≥ 1 in 5 min: reserved concurrency is too low or traffic spiked |
| `lambda-concurrency-high` | `ConcurrentExecutions` | > 80 % of reserved concurrency for 10 min |
| `latency-p95` | `AWS/ApiGateway` `Latency` p95 | > 1 s for 15 min (includes cold starts) |
| `db-cpu-high`, `db-memory-low` | unchanged | unchanged |
| `db-connections-high` (new) | RDS `DatabaseConnections` | > 80 % of `max_connections` for 10 min |
| `db-check-failing` | unchanged | unchanged |

Thresholds are starting values, as in the ECS design.

## 5. Estimated monthly cost

Same assumptions as [DESIGN.md](DESIGN.md#4-estimated-monthly-cost): `us-east-1`,
730 hours, about 1 request per second (2,628,000 requests per month), 1 GB of
logs, no free tier. Lambda assumptions: `arm64`, 512 MB, 100 ms average billed
duration (includes opening a DB connection per request). That duration is an
assumption, not a measurement.

Sources: AWS Price List API, `us-east-1`, checked 2026-12-15: Lambda
$0.20 per million requests and $0.0000133334 per GB-second (ARM, first tier);
HTTP API $1.00 per million requests; interface endpoint $0.01 per hour per AZ
plus $0.01 per GB; RDS Proxy $0.015 per vCPU-hour. The other rows are copied from
DESIGN.md.

| Item | Input | USD / month |
|---|---|---:|
| Lambda requests | 2.628 M × $0.20 / M | 0.53 |
| Lambda compute | 2.628 M × 0.1 s × 0.5 GB = 131,400 GB-s | 1.75 |
| API Gateway HTTP API | 2.628 M × $1.00 / M | 2.63 |
| Secrets Manager interface endpoint | 2 AZ × 730 h × $0.01 (data negligible) | 14.60 |
| RDS primary | unchanged | 27.96 |
| RDS read replica | unchanged | 13.98 |
| Secrets Manager | 1 secret, reads once per cold start | 0.41 |
| CloudWatch | 1 GB logs + 10 alarms | 1.50 |
| ECR | 0.5 GB | 0.05 |
| Route 53 health check | unchanged | 1.00 |
| NAT gateway, public IPv4, ALB | not created | 0.00 |
| **Total (default profile)** | | **64.41** |

| Scenario | How | USD / month |
|---|---|---:|
| ECS design (today) | DESIGN.md | 129.89 |
| Lambda, default profile | as above | 64.41 |
| Lambda, production profile | + RDS Proxy (2 vCPU × 730 h × $0.015 = 21.90) | 86.31 |
| Lambda, dev-lite | one Single-AZ DB (13.98), no replica, no endpoint (password in an encrypted environment variable) | 21.85 |

### Where the break-even is

The ECS design pays about $85/month for NAT, public IPv4, ALB and Fargate whether
or not there is traffic. The Lambda variant pays $14.60 fixed (the endpoint) and
then about **$1.87 per million requests** (Lambda requests, Lambda compute at the
assumptions above, and API Gateway). The fixed difference, about $70, is used up
at roughly **37 million requests per month, about 14 requests per second
sustained**. Above that, or with long request durations, ECS is cheaper; below
it, Lambda is. ECS would also add tasks at that load, so the real crossover is
somewhat higher.

## 6. When to choose which

| Choose Lambda when | Choose ECS when |
|---|---|
| Traffic is low, spiky or idle at night | Traffic is steady above about 14 requests per second |
| A cold start of about one second on the first request after idle is acceptable | p99 latency must be flat |
| Requests finish well under 15 s | Requests can run long, stream, or use WebSockets |
| The app does no work after the response (FastAPI `BackgroundTasks` may be frozen with the execution environment) | The app runs background work in the process |
| Fewer moving parts matters more than per-request cost | The database cannot take connection bursts and RDS Proxy is not wanted |

## 7. Implementation plan

Each slice is one pull request with `terraform plan` on the pull request, as today.

| # | Slice | Done when |
|---|---|---|
| 1 | App: changes 1 to 3 from section 1, plus a local test that runs the image with the adapter | **Done** (trial, section 9) |
| 2 | Bootstrap: Lambda, API Gateway and VPC endpoint permissions for the CI roles | Bootstrap applied, plan role can plan the new modules |
| 3 | Terraform: `modules/lambda` (function, alias, role, SGs, log group, Secrets Manager endpoint) and `modules/api_gateway` (HTTP API, stage, throttling, access logs) are **done** and used by the standalone trial root `terraform/lambda/`. Still open: custom domain on the API, optional RDS Proxy, and root toggles `enable_ecs`, `enable_lambda` and `dns_target = "alb" \| "api_gateway"` so one stack can run both during cutover | `terraform validate` and plan clean with both toggles on |
| 4 | Monitoring: Lambda and API Gateway alarms, `db-connections-high`; ALB/ECS alarms only when `enable_ecs` | Plan shows the alarm set per toggle |
| 5 | CI: `linux/arm64` build, Lambda wait and alias check, smoke test | A `main` run deploys and the smoke test passes against the API |
| 6 | Cutover: deploy Lambda next to ECS, test it, switch `dns_target` to `api_gateway`, watch alarms, then set `enable_ecs = false` (which also removes the NAT) | `/health` and `/db-check` answer from Lambda on the domain; ECS, ALB and NAT destroyed |

Rollback during cutover is a DNS switch back to the ALB, as long as `enable_ecs`
is still on.

## 8. Known limitations and risks

| Item | Note |
|---|---|
| Cold start | Measured in the trial (section 9): 1.0 to 1.4 s `Init Duration`, except the first cold start after a deploy, which hit the 10 s init limit and took 13.7 s end to end. The smoke test after each deploy absorbs that first cold start, so no user sees it |
| Connection per request | Inherited from the app. Acceptable with reserved concurrency as the cap; RDS Proxy or a connection reused across invocations is the fix if connection time dominates the duration |
| Destroying a VPC Lambda | Lambda releases its ENIs some time after the function is deleted, so a `terraform destroy` can wait on the security group and subnets for tens of minutes |
| Payload and time limits | 30 s API Gateway timeout; 6 MB synchronous Lambda payload. The current endpoints are far below both |
| ACM renewal | Same issue as in DESIGN.md: the certificates' validation records are missing, and the API custom domain uses the same certificates |
| No WAF | HTTP APIs cannot attach WAF. If needed, put CloudFront with WAF in front, or use a REST API |

## 9. Trial deployment, 2026-12-15

The default profile (section 5, without RDS Proxy) was deployed from
`terraform/lambda/` into the project account in `us-east-1`, checked, and
destroyed the same day. It used the default `execute-api` URL, because the ACM
certificates for `aethrclothes.shop` expired on 2026-12-12 and 2026-12-13.

### How it was deployed

```bash
cd terraform/lambda
cp backend.hcl.example backend.hcl            # fill in the bucket; key is fastapi-postgres-lambda/terraform.tfstate
terraform init -backend-config=backend.hcl
TAG=trial-$(date +%Y%m%d%H%M)
terraform apply -target=module.ecr -var image_tag=$TAG
REPO=$(terraform output -raw ecr_repository_url)
aws ecr get-login-password | docker login --username AWS --password-stdin "${REPO%%/*}"
# One platform and no attestations: Lambda needs a single image manifest, not an index.
docker buildx build --platform linux/arm64 --provenance=false --sbom=false -t "$REPO:$TAG" --push ../../k8s-event-api
terraform apply -var image_tag=$TAG
curl "$(terraform output -raw api_url)/db-check"   # also absorbs the first cold start
terraform destroy -var image_tag=$TAG
```

### Results

| Check | Result |
|---|---|
| Apply | 43 resources, about 28 minutes: RDS primary 13m46s, replica 8m54s, Lambda function 3m51s (ENI creation) |
| `/health`, `/db-check`, `/`, `POST /events`, `GET /events`, `/stats` | All 200; the row written through Lambda was read back. Unknown path: 404 |
| ENIs | One `lambda` ENI per private subnet (`us-east-1a`, `us-east-1b`), private IPs only |
| No NAT, no public IP | 0 NAT gateways and 0 public IPs in the VPC |
| Secret | No `DB_PASSWORD` in the function's environment; the app read it through the VPC endpoint and connected |
| RDS | Primary Multi-AZ (1a, standby 1b), replica in 1b, neither publicly accessible; port 5432 not reachable from the internet |
| Non-HTTP invocation | `aws lambda invoke` with an event-shaped JSON payload returned 404 from `/_lwa/passthrough`; the event count did not change. With the adapter's default `/events` it would have reached `POST /events` |
| First cold start after deploy | `INIT_REPORT Init Duration: 10000.36 ms, Status: timeout`; Lambda retried the init inside the invocation, which then succeeded. 13.7 s for the client |
| Later cold starts (8 parallel requests) | `Init Duration` 1,030 to 1,361 ms; 2.1 to 2.5 s for the client in Vietnam, about 0.9 s of which is network |
| Warm requests | 35 to 48 ms billed per DB request (connection opened per request), 2 to 4 ms for `/health`; 123 MB of 512 MB used |
| Destroy | 43 resources, 22 minutes; 0 leftovers in the sweep. Waiting on Lambda to release its ENIs took most of it: private subnets 15 min, the function security group 21m31s |
| Schema race (local, PostgreSQL 17) | 20 concurrent `CREATE TABLE IF NOT EXISTS` without the lock: 17, 1 and 2 failures in three runs (`UniqueViolation` on `pg_type_typname_nsp_index`); with the advisory lock: 0 |

### What the trial changed in this design

- The 100 ms billed duration in section 5 is conservative: the measured 35 to
  48 ms halves the Lambda compute row (1.75 to about 0.80 USD at 1 request per
  second).
- The account's Lambda concurrency limit is 10. Reserved concurrency needs a
  quota increase first (section 3).
- The first cold start after each deploy can exceed the 10 s init limit while
  the new image is not yet cached. Keep the smoke test as a warm-up step in CI.
- Not deployed in the trial: alarms (section 4), RDS Proxy, the custom domain.
