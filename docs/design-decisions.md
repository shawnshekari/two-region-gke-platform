# Design decisions

This document explains why the system looks the way it does.

## The rule for tradeoffs

We optimise for reliability first, serviceability second and speed third. When two options
conflict, the more reliable one wins.

## Main decisions

| Decision | Alternatives | Why |
|---|---|---|
| Two GKE Standard clusters in two regions | Autopilot; one regional cluster | Standard shows the node pool design that the assignment describes, and two regions survive the loss of a cluster. Autopilot would mean less work for the operations team and is worth revisiting. |
| Multi-cluster Gateway | Multi Cluster Ingress; ingress-nginx | It gives one global address with automatic failover and uses the standard Gateway API. ingress-nginx was retired in March 2026 and no longer receives security fixes. |
| One shared Cloud SQL database | A database per cluster; storage inside each pod | Every pod must give the same answer. Separate copies would disagree with each other and lose data on a restart. |
| Private nodes with Cloud NAT | Nodes with public IP addresses | Nodes that cannot be reached from the internet are the right default for a financial firm, and worth the cost of NAT. |
| A Cloud Logging sink to BigQuery | A custom log loading script | It is the managed route, has no code to maintain, and also covers cluster and load balancer logs. |
| Grafana Cloud | Grafana inside a cluster | The dashboard stays available when a cluster is down, which is when it is needed most. |
| Secret Manager and Workload Identity | Kubernetes Secrets and exported keys | No long-lived Google Cloud keys are stored in the clusters. |
| Four roles with least access, enforced in Google Cloud and Kubernetes | Broad project roles such as Editor | People can do their own job and no more, so one mistake or one stolen account does less damage. |
| Blue/green releases with a gradual traffic shift | Rolling updates only | A bad version can be undone in one step, because the old version is still running. The cost is extra capacity during a release, and both versions must work with the same database schema. |
| Two Terraform stacks | One stack | The clusters can be destroyed without losing the logs, images and dashboards. |

## Why two regions and not three

The assignment asks for two clusters, and a third region would not improve the slowest
recovery. The database would still have one main copy, and a person would still have to
promote another copy if that region failed. We would pay for about 50% more cluster
capacity and have more to operate.

We would add a third region if one of these became true:

- **The business needs automatic regional failover with no data loss.** Databases that
  offer this, such as multi-region Spanner, need a third location so that a majority can
  agree on which data is correct. We would change the database first, because that is the
  real limit.
- **The service must survive a second failure,** such as losing one region while another is
  down for maintenance.
- **The service is large enough for it to save money.** With two regions, each must be able
  to carry all the traffic, so we pay for 200% of what we need. With three, each must carry
  half, so we pay for 150%.
- **Customers are far away,** or rules require data to stay in a certain place.

The Terraform takes its regions from a list, so adding one is mostly a settings change.

## What was left out, and when we would add it

| Feature | Why it is not built | When we would add it |
|---|---|---|
| Shared VPC | Optional in the assignment, and it needs an organisation with several projects | When a central network team owns the network |
| Anthos Service Mesh | Optional, and heavy for two services | When many services need mutual TLS or traffic splitting |
| Internal load balancers | The applications call each other inside the same cluster, where a normal Kubernetes Service is enough and costs nothing | When a service outside the clusters has to call one of ours privately |
| Managed Prometheus | Optional, and it charges for each measurement. Google's free metrics cover processor load, memory and restarts. | When the applications publish their own business metrics |
| Backups of the clusters | They hold nothing that cannot be created again. Terraform and the Helm charts describe everything, and all data is in Cloud SQL, which has backups. Google looks after the cluster's own database (etcd). | When an application stores data inside a cluster. We would then use Backup for GKE. |
| Backups of the images | The repository contains everything that is needed to build them again | When rebuilding an old version exactly becomes a requirement |

## Practices we would add as the service grows

These are deliberately not built. For two small services they would add more to maintain
than they return today. Each one has a point at which it becomes worthwhile.

| Practice | What it gives us | When we would add it |
|---|---|---|
| Automatic deployment from GitHub, with keyless sign-in to Google Cloud | Nobody deploys from their own computer, and no cloud keys are stored | First, as soon as a cluster stays up permanently |
| Cost labels by team and service | Cost per service or per million requests, and not only one total bill | Before the first monthly cost review |
| Replicas spread across zones, with strict time and retry limits on every call | Losing a zone or having one slow service does not spread | With the move to regional clusters |
| Company-wide guardrails, such as blocking public IP addresses and exported keys | Unsafe settings are blocked rather than found later | When the project joins the company's Google Cloud organisation |
| VPC Service Controls | It is harder to copy data out of BigQuery or Cloud Storage, even with stolen credentials | Before any customer data is stored |
| Audit logs of who read which data | Evidence for investigations and auditors | Before any customer data is stored |
| Log retention rules, and keeping customer data out of logs | Lower cost and less exposure | Before any customer data is stored |

We also considered some popular tools and decided against them. A GitOps tool such as Argo
CD is useful with many services and teams. Chaos testing tools are useful once manual
failure drills stop finding problems. A second cloud provider would roughly double the
operating work, and two regions already meet the recovery targets.

## Access practices that depend on people

The four roles are enforced by the platform. These three controls also need a team and a
process, so they are described here and not built.

- **Temporary emergency access.** Nobody holds full administrator rights day to day. In an
  incident, an engineer requests them with a reason, they expire after a short time, and
  every action is logged and reviewed afterwards.
- **Regular access reviews.** Each quarter, team leads confirm that every person still needs
  the access they have. Access is removed as soon as someone changes role or leaves.
- **Nobody approves their own release.** The person who wrote a change cannot be the only one
  who approves it. The pipeline enforces this, and the audit log shows who approved what.

A production version of `events-api` would also replace the shared API key with user sign-in,
so that each action can be traced to a person.

## Settings that differ in production

The Terraform supports both. The test deployment used the smaller option to limit cost. The production
options are written, but [they have not been tested](architecture.md#what-was-tested-and-what-was-only-designed).

| Setting | Test deployment | Production |
|---|---|---|
| GKE clusters | Zonal | Regional |
| Cloud SQL | One instance with backups | Regional high availability with a cross-region replica |
| Cloud SQL edition | Enterprise (Google promises 99.95%) | Enterprise Plus (99.99%), to leave room in the error budget |

## Decisions made during the build

Each new decision is added here with its date and reason.

**2026-12-28: test transactions are marked with a key and not with a simple flag.** A flag such
as `test=true` could be sent by anyone, who could then hide real activity from the dashboards.
The key proves who sent the request. The services store only a fingerprint of it, so a leak from
a service does not reveal the key. The key is a shared secret, so in a larger organization we
would replace it with short-lived identity tokens issued to the CI/CD system.

**2026-12-28: GitHub checks every change, but does not deploy.** The checks run the same scripts
that a developer runs: code style, tests, charts, image builds and known vulnerabilities. They
have no access to Google Cloud. Automatic deployment needs a cluster that is always running, and
ours exist only for a few hours at a time.

**2026-12-28: no password is ever in Terraform's state file.** Terraform normally writes down every
value that it creates, including passwords. Ours are created with settings that Terraform sends to
Google but does not store. Each password goes to Secret Manager first and is read back from there
for the database, so both always hold the same one, even if a run stops halfway.

**2026-12-28: images are deployed by their content and not by their version number.** A signature
belongs to the exact content of an image. The release script therefore looks up the content behind a
version and deploys that. A version number that was moved to other content would be refused.

**2026-12-28: the database logs are limited on purpose.** We record connections, slow statements
and changes to the structure, but not every statement, because statements contain the content of
events. The job that prepares the database sends only a one-way hash of the application's password,
since the database would otherwise write the password into its log.

**2026-12-28: the release scripts are the same for the local cluster and the cloud.** One variable,
`TARGET`, chooses between them, and the cloud has to be asked for each time. A release that was
tested locally therefore takes the same steps in Google Cloud.

**2026-12-28: the subnets are calculated and not written down.** Each region gets one address range
and divides it by a fixed rule. A third region needs one more entry in a list, and its subnets
cannot overlap with each other.

**2026-12-28: one session in Google Cloud, and no failover test.** The assignment does not expect a live
test. One session proved that the platform can be created, used and removed, and it found faults that no
local test had shown. Failover is part of the design but was not tested, and
[the architecture page](architecture.md#what-was-tested-and-what-was-only-designed) says so.
