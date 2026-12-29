# PLAN — Schwab take-home assignment (GCP architecture)

First planned 2026-12-28 and rewritten the same day after a review against
Schwab's brief. This version replaces the earlier one completely.

How to read this file: **DECIDED** items are settled. **OPEN** items need Shawn's explicit
call before any code depends on them. When an OPEN item is decided, move it into DECIDED
with a date.

**Status: approved by Shawn on 2026-12-28. Phases 1 to 4 were built the same day and are
committed. The foundation exists in Google Cloud. Session A of phase 5 is done: the platform was
created, used and completely deleted (`docs/first-cloud-session.md`). Shawn decided that no more sessions
are needed (decision 27). The dashboard and the documents of phase 6 are written. Phase 7,
the submission, is next.**

## What we are submitting

Schwab grades the repository only. Nobody will deploy it, and nothing has to be running
when they read it. The repository therefore has to prove every claim by itself, with
readable code, clear documents, and evidence captured from a real deployment.

| Graded item in the brief | What the repository will contain |
|---|---|
| Working cluster with accessible application endpoint | Screenshots and command output from two real GKE clusters behind one public HTTPS address |
| Screenshot or export of Grafana dashboard | Both: a screenshot and the exported dashboard JSON |
| Sample BigQuery queries demonstrating log analysis | SQL files, each with its committed result, run against logs that GKE exported |
| Troubleshooting scenario | The faults of the first session, in `docs/first-cloud-session.md` |
| Terraform to reproduce the entire setup | `terraform/`, applied for real and then destroyed |
| Architecture diagram | The GCP design, as Mermaid and as PNG |
| Step-by-step setup instructions | `docs/setup.md` |
| BigQuery schema and the queries used in Grafana | `docs/bigquery.md` and `queries/` |
| Design decisions and rationale | `docs/design-decisions.md` |
| Effective use of AI (expected by Schwab, not written in the brief) | `docs/how-ai-was-used.md` |

## Strategy in one paragraph

GCP is the deliverable and the local machine is only a test bench. One small local
cluster catches application and chart mistakes for free. Terraform then builds the real
system in GCP during a few short sessions: two GKE clusters in two regions, Cloud SQL,
a global load balancer, and the log export to BigQuery. We capture the evidence, destroy
everything that costs money, and submit the repository.

## DECIDED (all 2026-12-28)

1. **GCP is the deliverable.** Local results are never presented as the working system.
   If a document mentions the local cluster, it says that it was used for testing.
2. **The repository stays local until submission.** Nothing is pushed to any remote before
   phase 7. The git history was restarted after planning, so it begins with this plan and
   shows the work phase by phase.
3. **Spending limit: $25 in total.** See "Spending rules" below. No agent runs
   `terraform apply` or `terraform destroy` without Shawn's go-ahead for that session.
4. **Local test bench: one k3d cluster on rootless podman**, already proven in phase 0.
   It runs both applications and one Postgres. There is no second local cluster, no
   local Grafana or Prometheus, no homemade failover router, and no `bq load` script.
5. **Traffic uses the Kubernetes Gateway API in both places.** Locally that is the
   Traefik that ships with k3s, with its Gateway provider turned on. In GCP it is the GKE
   multi-cluster Gateway, which creates one global external HTTPS load balancer.
   ingress-nginx is not used, because it was retired in March 2026 and no longer
   receives security fixes.
6. **Application state lives in one shared Postgres database.** Locally it is a Postgres
   pod, and in GCP it is Cloud SQL for PostgreSQL. No pod keeps its own copy of any data,
   in memory or on disk. This replaces the earlier design, in which every pod had its own
   SQLite file and two pods could give different answers to the same question.
7. **Logs reach BigQuery through a real Cloud Logging sink.** The queries are written
   against the tables that the sink creates, so they match what GKE produces.
8. **Grafana is Grafana Cloud's free tier**, because the assignment asks for
   cloud-hosted Grafana. It reads BigQuery and Cloud Monitoring.
9. **Terraform covers the whole design.** The assignment's free-tier note is a reason
   not to run a feature. It is never a reason to leave the feature out of the code.
10. **Terraform is written early**, before the dashboard and the documents, because it
    carries the most risk.
11. **Shawn's engineering requirements.** These apply to every app, script and chart:
    - **Fail fast, at every level.** Apps validate their configuration at startup and
      exit with a clear message when it is wrong. Shell scripts use
      `set -euo pipefail`. Terraform variables have validation blocks. There are no
      silent fallbacks.
    - **Check every parameter and log what was rejected and why.** This applies inside the
      code too, and not only where input arrives. A function refuses a wrong value itself,
      unless the type of the parameter already makes a wrong value impossible.
    - **Production-standard logging** in every process, with at least Info, Warning and
      Error levels. The JSON field is named `severity`, because that is the name Cloud
      Logging recognises.
    - **Full exception handling.** No bare `except:`. Every handler logs with context and
      returns a proper HTTP status.
    - **Descriptive, readable names** with no cryptic abbreviations.
    - **Concise comments in every file** that say what it does and why.
    - **Optimise for reliability, then serviceability, then speed**, in that order.
12. **Schwab's brief is not published.** It is their text, and it does not say that it may be shared.
    Shawn decided to remove it from the files and from the git history before publishing. (2026-12-28)
13. **The architecture diagram is a drawn picture,** `docs/images/architecture.svg`, with the same design
    as Mermaid text below it. The Mermaid layout crossed its arrows, and it only shows when GitHub's script
    loads.
14. **AI use is part of what Schwab is assessing,** so `docs/how-ai-was-used.md` is a
    deliverable. Update its phase record at the end of every phase with what the AI
    produced, what was wrong, and who caught it. Record mistakes honestly and as they
    happen, and never invent time savings or other numbers.
15. **Conventions.** Small conventional commits (feat/fix/docs/chore). Commits that the AI
    helped to write say so. Documents are written in plain, conversational English.
16. **Two regions, not three.** The regions are a list in the Terraform, so a third one is
    mostly a settings change. The reasoning is in `docs/design-decisions.md`.
17. **Each cluster must be able to carry the full expected load alone.** Otherwise a
    failover only moves the outage. The expected peak is 50 requests per second, and the
    release and failover tests run at that rate.

18. **Releases are blue/green**, with a gradual shift of traffic and an instant way back.
    See "Releases" below.
19. **Service targets, an error budget and a failure drill are part of the build.** See
    "Service targets" and "Failure drill" below.
20. **Everything else on the maturity list is discussed, not built.** The one exception is
    the automatic checks on GitHub, which Shawn added on 2026-12-28. They run the same
    scripts as a developer does, and they cannot reach Google Cloud. Automatic deployment is
    still only discussed, as are cost labels, company-wide guardrails and similar topics.
    They belong in `docs/design-decisions.md`. Do not add them to the code.

21. **Access control is built and proven, not only described.** See "Access control" below.
22. **Every feature we build must be visible in the observability.** A feature is not
    finished until its row under "What we can see" shows real data.
23. **The scope is closed.** New ideas go into `docs/design-decisions.md` as discussion
    unless Shawn decides otherwise.

24. **The submission is a public repository.** Schwab expects this (confirmed by Shawn).

25. **Claude Code with Claude Opus 5.6 does the build.** The local model no longer builds.
    Shawn decides when a review is needed and does it personally, and may also ask the local
    model for a review pass. Claude does not review its own work, because it is likely to
    miss its own mistakes. (Changed 2026-12-28. The earlier rule was a review of each phase in
    a new Claude session.)

26. **There is no domain name.** The load balancer uses a self-signed certificate on its IP
    address. The Cloud DNS and Google-managed certificate code is written and switched off
    by a variable, and the documents say what changes when a domain is supplied.

27. **No more sessions in Google Cloud after session A.** Schwab does not expect a live test. Failover,
    the database recovery options and the burn alerts stay in the design and in the code, and the
    documents say clearly that they were not tested. The list is in `docs/architecture.md`. This
    replaces every later mention of sessions B, C and D. (Decided by Shawn on 2026-12-28.)

28. **The leadership numbers are agreed.** Shawn has agreed with the recovery times (as estimates), the
    production cost, the ownership, the risks and the rollout in the README. (2026-12-28, was O-4.)

## OPEN

Nothing is open.

## The applications

Two small FastAPI services on Python 3.11, which is the newest version that Cloud
Profiler's documentation lists as supported.

**`quotes-api` (application A)** returns synthetic market quotes.
- `GET /quote/{symbol}` calculates the price from the symbol and the current time only.
  Every pod in both clusters therefore gives the same answer. A random walk kept in
  memory is not allowed, because it would differ from pod to pod.
- Only the symbols in a short, fixed list have quotes, and `GET /quote` returns the list. Any
  other symbol gets a 404 and its own log entry, so that unknown symbols can be counted. They
  are a caller's mistake, so they do not use up the error budget.
- `FAULT_RATE` (default 0) makes a share of requests fail with a logged error, so that
  the error panels have something to show.
- `GET /load?seconds=N` uses CPU so that autoscaling can be demonstrated. It is off by
  default, has a maximum duration, and is never routed through the public load balancer.

**`events-api` (application B)** stores events in the shared Postgres database.
- `POST /events` accepts a client-supplied event ID with a unique constraint, so a retry
  after a failover cannot store the same event twice.
- `GET /events` and `GET /events/stats` read from the shared database.
- When an event names a symbol, the service calls `quotes-api` and stores the quote. If
  that call fails, the event is still stored and a Warning is logged. This is the
  service-to-service call that Cloud Trace shows.
- A Kubernetes Job creates the schema. The pods do not.

**Shared by both services**
- `/health/live` only says that the process is running. `/health/ready` also checks
  dependencies. They are separate so that a database outage takes pods out of the load
  balancer without restarting all of them.
- Every response has a header naming the cluster that served it, which is how the
  failover evidence shows which cluster answered.
- Every request log has the same fields: `severity`, request ID, trace ID, cluster, release
  slot, version, route, status and duration. The BigQuery queries and panels rely on them.
- OpenTelemetry sends traces to Cloud Trace. Error logs carry the full stack trace so
  that Error Reporting groups them. Cloud Profiler is switched on by a setting.
- The database password is read from a mounted file. Locally the file comes from a
  Kubernetes Secret, and in GCP it comes from Secret Manager.
- When a service starts, it tests each service that it depends on, step by step (name lookup,
  connection, login), and logs every result in plain words. A failure is reported but does not
  stop the process, because the readiness check already keeps the pod out of service.
- Both services use one Helm chart with 2 to 4 replicas, CPU-based autoscaling, a pod
  disruption budget, resource requests and limits, and a non-root user.

**Test transactions and the regression test**
- A request with the header `X-Test-Key` is a test transaction. The key both marks the request
  and proves that it came from the CI/CD user, so nobody else can label a request as a test.
- Only the CI/CD user can read the key. The applications hold only its SHA-256 fingerprint, so
  they can check a key but cannot reveal it. A wrong key gets a 403 response and a Warning.
- Test events are stored with a marker, and customers never receive them. `events-api` passes
  the key on to `quotes-api`, and every log line of a request says whether it was a test.
- `tests/regression/` compares each ticker, company name and price range with a saved list. It
  also stores an event and proves that customers cannot see it. The release script runs it
  against each new version before any customer can reach that version.

**The test that protects item 6:** with several replicas running, write events through
the service address, then read from every pod directly. All pods must return the same
events, and the events must still be there after every pod has been restarted.

## Access control

Everyone gets the least access that lets them do their job. Google Cloud IAM and Kubernetes
RBAC (its own permission system) enforce the same four roles.

| Role | Can | Cannot |
|---|---|---|
| Dev | View applications, logs and dashboards | Change production or read secrets |
| Ops | Manage clusters, network and database settings | Use the database password or the API key |
| SRE | Release, roll back and run failovers | Change who has access |
| CI/CD | Upload images, deploy, and send test transactions | Change access or infrastructure |

- **Who holds each role** is a Terraform variable, so no real names are committed. For the
  tests, each role has a service account that Shawn can act as without creating a key.
- **`events-api` requires an API key** on every endpoint except the health checks. The key
  is kept in Secret Manager and read from a mounted file. A missing or wrong key gets a 401
  response and a Warning in the log, and the key itself is never logged. `quotes-api` stays
  open, so there is a public endpoint that anyone can try.
- **Network policies** deny traffic between pods by default. The allowed paths are the load
  balancer and its health checks to both applications, `events-api` to `quotes-api`,
  `events-api` and its schema Job to the database, and both applications to DNS and Google's
  APIs. k3s enforces the same kind of policy, so mistakes show up locally first.
- **The cluster control planes** accept connections only from approved addresses. The list
  is a variable and is never committed.
- **Two database accounts.** The application account can read and add events. A separate
  account, used only by the schema Job, can change the table structure.
- **A limit we state openly:** an Ops administrator who can manage Cloud SQL could reset a
  database password. The role does not prevent that, but the change appears in the audit log.

## Releases

Each application has two release slots in each cluster, named `blue` and `green`. One slot
serves customers while the other is idle or holds the next version.

1. **Install one cluster at a time.** `scripts/release.sh` installs the new version in the
   idle slot of the secondary cluster and checks it, then does the same in the primary. It
   stops at the first failure, and customers are not affected.
2. **Test before release.** A request with a preview header reaches the idle slot through
   the real load balancer. The header is a routing aid and not a security control. Every answer
   must come from the new version, and the regression test must pass.
3. **Match capacity.** The new slot must have as many ready pods as the live slot before it
   receives any customer traffic.
4. **Shift traffic** from 10% to 50% to 100% by changing the route weights, and check the
   error rate at each step.
5. **Keep the old slot running for 30 minutes.** `scripts/rollback.sh` returns all traffic
   to it with one change. After that, `scripts/remove_old_version.sh` removes it.

Two rules make the rollback safe:
- **Both versions must work with the same database schema.** Add new columns first, and
  remove old ones only in a later release, once no running version uses them.
- **Calls inside a cluster must switch too.** `events-api` calls `quotes-api` through an
  internal Service that does not pass through the Gateway. The release script points that
  Service at the new slot, one cluster at a time, and the rollback script points it back.

Pods finish the requests they already have before they stop. Locally the same route weights
work with Traefik, so the release and rollback scripts are tested for free first.

Cluster upgrades follow the same order. The two clusters have different maintenance windows,
and the secondary is always upgraded and checked before the primary.

## Service targets

Shawn set these on 2026-12-28. The first proposal was 99.9% and 300 ms.

| Target, over 30 days | Value |
|---|---|
| Requests that do not fail with a server error | 99.95% |
| Requests that our services answer within 100 ms | 99% |

- 99.95% allows about 22 minutes of full outage every 30 days. That is the error budget.
- The 100 ms are measured from the load balancer to the services and back. Time on the internet
  is left out, because it depends on where the caller is.
- **A known risk:** `events-api` in the second region has to reach the database in
  the first one, and one stored event needs several round trips. It may miss 100 ms there. We
  report what we measure, and change either the design or the target if it does. Locally, one
  event in 43 took 510 ms, because a connection to `quotes-api` timed out. 6,000 test connections
  afterwards showed no delay, so the cause is not known.
- **Measured in session A:** both targets were missed, with 99.91% and 96.1%. `events-api` took more
  than 100 ms for all 170 requests that the second region answered. `docs/first-cloud-session.md`
  explains why.
- [Google promises](https://cloud.google.com/sql/sla) 99.95% for the Enterprise edition of
  Cloud SQL with a standby. That is the same as our target, so the database alone could use up
  the whole budget of `events-api`. The Enterprise Plus edition promises 99.99% and would be the
  production choice. `quotes-api` has no database, so it does not have this problem.
- Terraform creates the targets in Cloud Monitoring from the load balancer's metrics, with
  two alerts: one for a fast burn that needs action now, and one for a slow burn that can
  wait for working hours. They belong to the `foundation` stack, so their history survives
  a teardown. The alert email address is a variable and is never committed.
- The dashboard shows the error budget remaining.
- **The policy:** when the budget is used up, the team pauses feature releases and works on
  reliability until the service is back within its target.
- One regional database promotion takes about 30 minutes, which is more than the whole monthly
  budget of `events-api`. Losing the primary region would therefore break the target for that
  month. The leadership summary should say this openly.

## Failure drill

**Not carried out (decision 27).** This describes how we would do it.

The failover tests are run as a drill and written up in `docs/failure-drill.md` as a
one-page blameless review: what we expected, what happened, how long it took, what
surprised us, and an owner role and due date for each improvement.

The drill has four parts: a bad release, the loss of a cluster, a database standby failover
and a regional promotion. For the bad release, the new version runs with a high
`FAULT_RATE`. The alert should fire, and the operator should roll back.

`docs/runbooks.md` has one short runbook for each part, written so that an on-call engineer
who has never seen the system can follow it. The drill is carried out by following the
runbooks, which is how we know that they work.

## Terraform

There are two separate stacks, so that the expensive half can be destroyed without losing
the evidence.

**`foundation`** stays up between sessions and costs pennies:
- the required APIs, with an optional folder and project creation module that is switched
  off by default
- IAM roles for Dev, Ops, SRE and CI/CD
- Artifact Registry with a cleanup policy
- the BigQuery dataset and the Cloud Logging sinks for application logs, GKE cluster
  logs (control plane and nodes), load balancer and Cloud Armor logs, Cloud SQL logs, denied
  network connections, and the audit log of administrator changes
- a central log bucket, a billing budget with alerts, and the Binary Authorization signer
- the service targets and their two burn alerts

**`platform`** costs money and is destroyed after every session:
- a VPC with separate subnets for each cluster, load balancing and operations, plus
  firewall rules, flow logs, Private Google Access and Private Service Access (which
  Cloud SQL uses)
- Cloud NAT, on by default, with private nodes that have no public IP addresses
- a `regions` variable that lists each region with its address ranges and says which one is
  primary. The subnets, NAT and clusters are created from that list. Helm deploys the
  applications to each cluster from a script, because Terraform cannot create one Helm
  provider per list entry.
- two VPC-native GKE Standard clusters in `us-central1` and `us-east1`, each with a
  general-purpose node pool, Workload Identity, and system, workload and control plane
  logging. GKE Dataplane V2 enforces the network policies and logs denied connections. A
  variable selects zonal clusters (sessions) or regional clusters (production), and another
  adds the optional system node pool. Node pools can grow enough to run both release slots
  during a release.
- fleet membership, multi-cluster Services and the multi-cluster Gateway
- Cloud SQL for PostgreSQL with a private IP, backups and point-in-time recovery.
  Variables turn on regional high availability and a cross-region replica. Both were
  off in session A.
- an uptime check on the public address and an alert on database replica delay. They are in
  this stack so that they do not raise false alarms after a teardown.
- a Cloud Armor policy with the preconfigured WAF rules and a rate limit
- Secret Manager secrets, the TLS certificate, the Cloud DNS zone (off by default), and
  the Binary Authorization policy

Provider versions are pinned, the lock file is committed, nothing personal is hardcoded,
and each stack has a `terraform.tfvars.example`.

**Described but not built**, because the assignment marks them optional: Shared VPC and
Anthos Service Mesh. `docs/design-decisions.md` says when we would add each one.

## Recovery targets

RTO is how long the service is down. RPO is how much recent data can be lost. These are
design estimates for the production settings, and none has been measured. The documents
must always say which numbers were measured and which are estimates.

| Failure | RTO | RPO | How it recovers |
|---|---|---|---|
| One pod | Seconds | 0 | The other pods keep serving |
| One whole cluster | About 1 minute | 0 | The load balancer moves the traffic |
| Database server or its zone | 1 to 2 minutes | 0 | Cloud SQL switches to its standby |
| Whole primary region, `quotes-api` | About 1 minute | Nothing stored | The load balancer moves the traffic |
| Whole primary region, `events-api` | About 30 minutes | Seconds to about 1 minute | A person promotes the replica and points the application at it |
| Bad data or accidental deletion | 30 to 60 minutes | Minutes | Point-in-time recovery |

With the two database options off, a database failure means restoring from a backup. That
could take an hour or more, and losing the region could lose up to a day of data.

## The Grafana dashboard

| Panel | Source |
|---|---|
| Application error rate over time | BigQuery |
| Request latency p50, p95 and p99 | BigQuery |
| Pod restart counts by namespace | Cloud Monitoring |
| CPU and memory use over time | Cloud Monitoring |
| Error budget remaining | Cloud Monitoring |
| Requests and errors by cluster and version | BigQuery |
| Database connections and replica delay | Cloud Monitoring |
| Blocked and refused requests, including unknown tickers | BigQuery |

The first four are the panels that the assignment requires.

Both sources keep their data after the clusters are gone, so the dashboard can be
finished without paying for clusters. Grafana gets a read-only service account key, which
is never committed and is deleted after the evidence is captured.

## What we can see

| Feature | What we record | Where we look |
|---|---|---|
| Both applications | Errors, duration, traces, grouped exceptions, profiles | Dashboard, Cloud Trace, Error Reporting, Cloud Profiler |
| Autoscaling | Pod count, CPU, and Kubernetes scaling events | Cloud Monitoring and a BigQuery query |
| Failover between clusters | Requests by the cluster that answered | Dashboard |
| Blue/green releases | Requests and errors by version and slot | Dashboard |
| Shared database | Connections, CPU, availability, failover events, replica delay | Dashboard and an alert |
| Call from `events-api` to `quotes-api` | Time spent in each service, and a Warning when the call fails | Cloud Trace and a BigQuery query |
| Cloud Armor | Requests blocked, and by which rule | Dashboard |
| API key | Requests refused with a 401 | Dashboard |
| Ticker list | Requests for unknown tickers, and which ones, without test transactions | Dashboard and a BigQuery query |
| Test transactions | Refused attempts to send one with a wrong key | A BigQuery query |
| Roles and access | Administrator changes, and changes that were refused | A BigQuery query on the audit log |
| Network policies | Denied connections, with source and destination | A BigQuery query |
| Image signing (Binary Authorization) | Deployments that were refused | A BigQuery query on the audit log |
| Service targets | Error budget remaining and how fast it is being used | Dashboard and two alerts |
| Public address | Regular test requests sent from several places around the world | Uptime check and an alert |
| Spending | Actual cost against the $25 limit | Budget alert and the session ledger |

There are four operational alerts: fast burn, slow burn, uptime check failed, and replica
delay above one minute. Each one links to a runbook. The uptime check matters because the
service targets are measured at the load balancer: if requests never arrive there, nothing
is counted as a failure. The replica delay alert protects the one-minute data loss target.

Reading data, as opposed to changing it, is not in the audit log by default. Turning that on
is one of the discussion topics in `docs/design-decisions.md`.

## Spending rules

- **Estimate:** calculated from Google's price list on 2026-12-28. The first guess was $0.50 an
  hour, which was too low.

  | Cost per hour | Session B, quiet | Session B, at its largest | Session C, quiet |
  |---|---|---|---|
  | Cluster nodes (4 or 8) and their disks | $0.30 | $0.59 | $0.30 |
  | Management of two clusters | $0.20 | $0.20 | $0.20 |
  | Database (one, or three with standby and replica) | $0.07 | $0.07 | $0.20 |
  | Load balancer, shared gateway, Cloud Armor and internet gateways | $0.09 | $0.13 | $0.09 |
  | **Total** | **$0.66** | **$0.99** | **$0.79** |

  Two hours for session A and six hours each for B and C add up to about $10 to $12. Google may
  deduct the management fee of one cluster. Logs and network traffic should add only cents.
- **A budget alert only sends a warning. It does not stop spending.** The rules below do
  that job.
- **Every session has a six-hour limit.** The start script schedules an automatic
  teardown on this machine before it creates anything.
- **Teardown order matters.** GKE creates the load balancer, so Terraform does not know
  about it. Delete the Gateway and routes first, wait until the load balancer and its
  endpoint groups are gone, and only then run `terraform destroy`. In the wrong order,
  the network cannot be deleted and the leftovers keep costing money.
- **A session is finished only when `scripts/check_leftovers.sh` finds nothing billable:**
  no clusters, machines, disks, addresses, forwarding rules, endpoint groups, routers or
  Cloud SQL instances.
- **Record the actual cost of every session** in the ledger below. Stop and talk to Shawn
  at $15. Stop completely at $25 and submit with the evidence we have, labelled honestly.

| Session | Date | Purpose | Actual cost |
|---|---|---|---|
| A | 2026-12-28, 6:06 to 8:03 PM | Create, test and delete the platform for the first time | About $1.30 to $2.00, estimated. Google's bill was not available yet. |

## Phases

Each phase ends with a check. Do not start the next phase until the check passes.

0. **Skeleton and local cluster test.** Done 2026-12-28.
1. **Local test bench.** `make up` creates one two-node cluster with Traefik's Gateway
   provider and Postgres, and `make down` removes it.
   *Check:* a test page answers through a Gateway route on `localhost:8082`, and
   `make down` followed by `make up` works twice in a row.
2. **Applications.** Both services, their unit tests, container images and Helm charts.
   Write the release and rollback scripts here too.
   *Check:* all tests pass, including the shared-database test above. Autoscaling adds
   replicas under load. A blue/green release and a rollback both complete under steady
   traffic with no failed requests.
3. **Terraform foundation.** Write and apply the `foundation` stack. This is the first
   step that touches GCP, and it needs Shawn's go-ahead. Push the images and send sample
   log entries through the sink.
   *Check:* the sample entries appear in BigQuery, and the draft queries return rows.
4. **Terraform platform.** Write the whole `platform` stack along with the session,
   teardown and leftover-check scripts. Nothing is applied in this phase.
   *Check:* `terraform fmt`, `validate`, `tflint`, a security scan and `plan` are clean. The
   session scripts pass their tests, which replace Google Cloud with stand-ins.
5. **GCP sessions.** Each one needs Shawn's go-ahead.
   - *Session A* proves that the platform can be created and completely removed. In between, about
     40 minutes of generated traffic fill Google's own dashboards for the first screenshots.
   - *Sessions B, C and D* were cancelled (decision 27).
   *Check:* the page about session A exists, and the leftover check is clean. Done 2026-12-28.
6. **Dashboard and documents.** Finish the Grafana dashboard, then write the documents
   and the leadership summary.
   *Check:* every row in the table at the top of this file links to something real.
7. **Submission.** See the checklist below.

## Evidence to capture

The pictures are in `docs/images/`, and the captions are in `docs/first-cloud-session.md`.

**Before every session:** the first log lines of a new table can go missing. Send some traffic, wait
ten minutes, and compare the row count with the source before capturing any evidence.

**Session A: the first dashboards** (done, see `docs/first-cloud-session.md`)

Shawn left out the planned incident during the session, because the real faults made a better
analysis. This was the plan:
- run `scripts/demo_traffic.py` for about 40 minutes. Every caption says that this traffic was
  generated.
- the two service targets with their error budgets. Take this one first, while all is well.
- then a real incident, because Shawn decided that a missed target with a full analysis is worth more
  than a perfect chart. Release a version that fails 20% of quote requests, wait for the fast burn
  alert to arrive by email, and only then roll back. 99.95% allows about 50 errors in 100,000
  requests, so a few minutes use up the whole budget.
- the analysis, in `docs/failure-drill.md`: the timeline (release, first error, alert, rollback,
  recovery), the budget used, which version and cluster failed according to BigQuery, one failing
  trace, the grouped error, and what we would change. Compare every number with the traffic
  program's own count.
- the load balancer, both clusters, the database, Cloud Armor, and one trace through both services
- no picture may show an email address, a billing account or a home address

**Session B: the platform and releases** (cancelled, kept as a list of what we would test next)
- first write the access and autoscaling checks for the cloud. `check_access.sh` and
  `check_autoscaling.sh` only work on the local cluster.
- `terraform apply` finishing, and later `terraform destroy` finishing
- both clusters, their nodes, and the pods of both applications in each cluster
- both applications answering at the public HTTPS address
- cluster failover: requests at the full expected peak while the applications in the
  **primary** cluster are taken down, showing how long the secondary cluster took to take
  over and that it carried the whole load without raising the error rate
- a blue/green release under steady traffic, showing each step and no failed requests
- a bad release, moved here from session A: the fast burn alert arrives by email, and the rollback
  works. Allow about 15 minutes, because Google needs several minutes for each change of traffic.
- the corrected release steps, which wait until the new version gets its share of the traffic
- the response time under steady traffic, changing one thing at a time
- the uptime alert must start only after the address works
- the same events returned by both clusters
- autoscaling adding and removing pods
- Cloud Armor blocking a harmless test request that matches a WAF rule
- access control: the Dev role being refused a production change, `events-api` rejecting a
  request without a key, a blocked connection from `quotes-api` to the database, and the
  application's database account being refused a table change. Hide the key in every capture.
- a trace covering both services, a grouped error in Error Reporting, and a Cloud Profiler
  view
- a few deliberate pod restarts, so that the restart panel has data
- each row of "What we can see" showing real data. The database rows are finished in session C.
- each BigQuery query and its result

**Session C: the database** (cancelled, kept for the same reason)
- standby failover: trigger a Cloud SQL failover while numbered events are being written,
  then record how long writes failed and whether any confirmed event is missing
- regional promotion (last): stop the primary applications and database, promote the
  replica, and point `events-api` in the secondary cluster at it. Record the total time and
  compare the confirmed events with the stored ones to measure the data loss.

## Limits we state openly

- Failover protects against losing a cluster. Losing the whole primary region also needs
  the Cloud SQL replica to be promoted, which is a documented manual step. It is manual on
  purpose, because promoting too early can lose data or leave two databases that disagree.
- The multi-cluster Gateway is configured from the primary cluster. If that cluster is
  lost, traffic keeps flowing but the routes cannot be changed until it is restored.
- `events-api` uses one shared API key, which identifies an application and not a person. A
  real service would need user sign-in.
- Test events stay in the database, because the application's account is not allowed to delete
  anything. Each release of `events-api` adds two. A real service would remove old ones on a
  schedule.

## The leadership summary (one page, at the top of the README)

- the recommendation in three sentences, and the main tradeoffs
- the estimated monthly cost of running this in production, with the assumptions
- recovery time, recovery point and availability targets
- who owns what across Dev, Ops, SRE and CI/CD
- the top five risks and what we would do about each
- a phased rollout of about four weeks, where each step ends with a result (Shawn found the first draft
  of 30, 60 and 90 days far too slow)

## Submission checklist (phase 7)

- [x] A search of every file finds no personal email, home network address, billing
      account, project secret or service account key. Screenshots are checked by eye.
- [ ] `docs/PLAN.md` and `docs/troubleshooting-log.md` are included, because they show how the
      AI was directed. Read both once more as a reviewer would.
- [x] `docs/how-ai-was-used.md` has an entry for every phase and its lessons are written.
- [x] Every commit in the history passes the same search, and the repository is then pushed
      to a new public GitHub repository.
- [ ] Every link, diagram and image works when the repository is viewed on GitHub.
- [x] GitHub Pages is turned on, so that the HTML report opens as a web page, and the README links to
      that page. GitHub itself only shows the code of an HTML file.
- [x] The numbers in the report (HTML and PDF) are the same as in the README.
- [ ] Shawn has read every document and can explain every decision without notes.
- [ ] The Grafana key is deleted and the final leftover check is clean.

## Repository layout

```
├── README.md                (leadership summary, diagram, links to evidence)
├── Makefile
├── apps/
│   ├── Dockerfile           (builds both services)
│   ├── service-common/      (logging, health, tracing and startup checks)
│   ├── quotes-api/          (source and tests)
│   └── events-api/          (source, tests and database schema)
├── deploy/
│   ├── charts/              (web-service for both applications, traffic, and public-gateway)
│   ├── google-cloud/        (cluster settings that only exist there)
│   └── values/              (settings of each application)
├── .github/workflows/       (automatic checks of every change)
├── tests/
│   ├── regression/          (checks a running version, and the saved answers)
│   └── session/             (tests the session scripts without Google Cloud)
├── local/                   (the local test cluster)
├── terraform/
│   ├── modules/
│   ├── foundation/          (stays up, costs pennies)
│   └── platform/            (created and destroyed each session)
├── queries/                 (*.sql, and results/)
├── dashboards/              (exported Grafana JSON)
├── scripts/                 (session start, teardown, leftover check, release, rollback)
└── docs/
    ├── architecture.md      ├── setup.md
    ├── design-decisions.md  ├── bigquery.md
    ├── first-cloud-session.md  ├── local-environment.md
    ├── troubleshooting-log.md  ├── runbooks.md
    ├── how-ai-was-used.md   ├── PLAN.md
    ├── images/              (pictures from the Google Cloud session)
    └── images/              (the architecture diagram and the screenshots)
```
