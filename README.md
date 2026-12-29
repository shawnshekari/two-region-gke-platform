# Two-region GKE platform on Google Cloud

Two web applications run on two GKE clusters in two regions, behind one global HTTPS load
balancer. Logs go to BigQuery, dashboards are in Grafana Cloud, and Terraform builds all
of it. The original brief is in [ASSIGNMENT.md](ASSIGNMENT.md).

> **Status: in progress.** Terraform has created the whole platform in Google Cloud, and removed it
> again. [The first session](docs/first-cloud-session.md) shows it running, with pictures, and
> explains what broke. **Failover between the regions is part of the design, but it was not tested.**
> [This list](docs/architecture.md#what-was-tested-and-what-was-only-designed) separates what was tested
> from what was only designed. The leadership summary is not written yet.

## Leadership summary

To be written once the deployment has produced real numbers. It will cover the
recommendation and main tradeoffs, production cost, recovery targets, team ownership, top
risks, and a 30/60/90-day rollout.

## Architecture

The diagram and the full request path are in [docs/architecture.md](docs/architecture.md).

## Where to find each deliverable

**Reviewing with a checklist?** [docs/coverage.md](docs/coverage.md) goes through the assignment in its own
order, and says for each item where it is and whether it was tested.

| Deliverable | Location | Status |
|---|---|---|
| Working cluster with accessible endpoint | [docs/first-cloud-session.md](docs/first-cloud-session.md) | Done |
| Grafana dashboard screenshot and export | [docs/dashboard.md](docs/dashboard.md) and [dashboards/](dashboards/) | Done |
| Sample BigQuery queries with results | [queries/](queries/) | Six queries, with results from GKE |
| Troubleshooting scenario | [docs/first-cloud-session.md](docs/first-cloud-session.md#what-broke-and-how-we-found-out), and the [full log](docs/troubleshooting-log.md) | Written |
| Runbooks | [docs/runbooks.md](docs/runbooks.md) | Written, mostly not tried yet |
| Terraform | [terraform/](terraform/) | Created and removed once |
| Architecture diagram | [docs/architecture.md](docs/architecture.md) | Written |
| Setup instructions | [docs/setup.md](docs/setup.md) | The main steps are written |
| BigQuery schema | [docs/bigquery.md](docs/bigquery.md) | Written |
| Design decisions | [docs/design-decisions.md](docs/design-decisions.md) | Draft |
| How AI was used | [docs/how-ai-was-used.md](docs/how-ai-was-used.md) | Updated each phase |

## How it is tested and proven

A small local Kubernetes cluster is used to test the applications and charts. The system
itself runs on Google Cloud: Terraform creates it, the evidence is captured, and Terraform
destroys it again so that it does not keep costing money. The evidence in this repository
comes from Google Cloud unless it is labelled as local testing.
