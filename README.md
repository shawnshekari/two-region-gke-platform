# Two-region GKE platform on Google Cloud

Two web applications run on two GKE clusters in two regions, behind one global HTTPS load
balancer. Logs go to BigQuery, dashboards are in Grafana Cloud, and Terraform builds all
of it. The original brief belongs to Schwab and is not published here.

**Reviewing with a checklist?** [docs/coverage.md](docs/coverage.md) goes through the assignment in its own
order, and says for each item where it is and whether it was tested.

**Only a few minutes?** The [three-page report](https://shawnshekari.github.io/two-region-gke-platform/two-region-gke-report.html) has the
result, what broke and what comes next. It is also available [as a PDF](docs/two-region-gke-report.pdf).

## The four assessed items

| Item | Where |
|---|---|
| Working cluster with an accessible application endpoint | [The first cloud session](docs/first-cloud-session.md) |
| Grafana dashboard, as a screenshot and an export | [The dashboard](docs/dashboard.md) and [its export](dashboards/two-region-gke.json) |
| Sample BigQuery queries that show log analysis | [Queries](queries/) and [their results](queries/results/) |
| Troubleshooting scenario | [What broke, and how we found out](docs/first-cloud-session.md#what-broke-and-how-we-found-out) |

![The dashboard in Grafana Cloud](docs/images/20-grafana-dashboard.png)

## Leadership summary

**Recommendation.** I recommend running both applications in two regions behind one address, with one shared database.
Losing a cluster should then cost about a minute, and a bad release can be undone without installing
anything. Before real customers depend on it, I would test the failover and fix the slow responses described below.

**What I know, and what I expect**

| | Measured on 2026-12-28 | Target or estimate |
|---|---|---|
| Correct answers during 45 minutes of generated traffic | 148,485 of 148,500 | |
| Requests without a server error | 99.91%, mostly because of my own release tests | Target: 99.95% |
| Requests answered within 100 ms | 96.1% | Target: 99% |
| Creating or removing the whole platform | About 8 minutes to create the infrastructure, 20 to remove it | |
| Losing one cluster | Not tested | Estimate: about 1 minute, no data lost |
| Losing the primary region | Not tested | Estimate: about 30 minutes, and up to 1 minute of data |

**The main tradeoffs**

- **Two regions, not three.** A third would cost about half as much again in clusters and would not speed up
  the slowest recovery, which is the database.
- **One database, not one for each region.** Every customer sees the same data. In return, a person has to
  decide to promote the copy if the primary region is lost.
- **Reliability before speed.** Old and new versions run side by side during a release, which needs more
  capacity for a short time.

**Cost.** About **$1,200 a month** in production, calculated from Google's price list on 2026-12-28.

| Part | Each month |
|---|---|
| Database with a standby and a copy in the second region (Enterprise Plus, 2 processors, 100 GB) | $605 |
| Six machines, one in each of three zones in both regions, with disks | $325 |
| Management of two clusters | $145 |
| Load balancer, firewall and internet gateways | About $95 |

Logs, traces and network traffic come on top and depend on the number of requests. Discounts for longer
commitments are not included. The smaller test configuration would cost about $480 a month if it ran all the
time. My one session cost about $2.

**Who owns what**

| Team | Owns | May not |
|---|---|---|
| Dev | The applications, their tests, and fixing what the error budget shows | Change production |
| Ops | Clusters, network, database settings and cost | Read the application's secrets |
| SRE | Service targets, alerts, runbooks, releases and failover | Change who has access |
| CI/CD | Building, signing and deploying images | Change access or infrastructure |

**The top five risks**

| Risk | What I would do |
|---|---|
| Failover has never been tested | Test it before launch, and then every three months |
| Responses are too slow, and always in the second region for `events-api` | Find out where requests wait, and use fewer trips to the database |
| Promoting the database needs a person and takes about 30 minutes | Practise it with the [runbook](docs/runbooks.md#regional-database-promotion). Consider a multi-region database if that is too long. |
| Google's gateway controller stopped once, and I do not know why | Watch it with an alert, and open a case with Google |
| Releases still start from an engineer's computer | Deploy from GitHub, without stored keys |

**Rollout: about four weeks.** Building is no longer the slow part. The first session went from no
clusters to live test traffic in under an hour, including the time to fix what broke. The time goes into proving that the platform is safe, so each step
ends with a result and not with a date.

| Step | About | Done when |
|---|---|---|
| 1. Make it ready for production | Week 1 | The production settings, a real domain name and automatic deployment work, and responses are within the target |
| 2. Break it on purpose | Week 2 | Failover, database recovery and a bad release have been practised with the runbooks, and the recovery times are measured |
| 3. Move customers over | Weeks 3 and 4 | Traffic has gone from 1% to 10%, 50% and 100%, and each step stayed within the error budget for a few days |

The weeks are my proposal. They do not include the company's own security review and change approvals, which may
take longer than the technical work.

## Architecture

![Two GKE clusters behind one global address, with one shared database](docs/images/architecture.svg)

The path of a request, step by step, is in [docs/architecture.md](docs/architecture.md).

## The other deliverables

| Deliverable | Where |
|---|---|
| Terraform for the entire setup | [terraform/](terraform/) |
| Architecture diagram | [docs/architecture.md](docs/architecture.md) |
| Setup instructions | [docs/setup.md](docs/setup.md) |
| BigQuery schema, and the queries used in Grafana | [docs/bigquery.md](docs/bigquery.md) |
| Design decisions and reasons | [docs/design-decisions.md](docs/design-decisions.md) |
| Runbooks | [docs/runbooks.md](docs/runbooks.md) |
| How AI was used | [docs/how-ai-was-used.md](docs/how-ai-was-used.md) |

## How it is tested and proven

A small local Kubernetes cluster is used to test the applications and charts. The system
itself runs on Google Cloud: Terraform creates it, the evidence is captured, and Terraform
destroys it again so that it does not keep costing money. The evidence in this repository
comes from Google Cloud unless it is labelled as local testing.

**Failover between the regions is part of the design, but it was not tested.**
[This list](docs/architecture.md#what-was-tested-and-what-was-only-designed) separates what was tested from
what was only designed.
