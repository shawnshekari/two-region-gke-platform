# Two-region GKE platform on Google Cloud

Two web applications run on two GKE clusters in two regions, behind one global HTTPS load
balancer. Logs go to BigQuery, dashboards are in Grafana Cloud, and Terraform builds all
of it. The original brief is in [ASSIGNMENT.md](ASSIGNMENT.md).

> **Status: in progress.** The design is written, and both applications work in the local
> test cluster. The Terraform and the evidence from Google Cloud do not exist yet.

## Leadership summary

To be written once the deployment has produced real numbers. It will cover the
recommendation and main tradeoffs, production cost, recovery targets, team ownership, top
risks, and a 30/60/90-day rollout.

## Architecture

The diagram and the full request path are in [docs/architecture.md](docs/architecture.md).

## Where to find each deliverable

| Deliverable | Location | Status |
|---|---|---|
| Working cluster with accessible endpoint | `docs/evidence/` | Not started |
| Grafana dashboard screenshot and export | `docs/assets/` and `dashboards/` | Not started |
| Sample BigQuery queries with results | `queries/` | Not started |
| Troubleshooting scenario | `docs/troubleshooting.md` | Issue chosen, write-up not started |
| Terraform | `terraform/` | Not started |
| Architecture diagram | [docs/architecture.md](docs/architecture.md) | Draft |
| Setup instructions | [docs/setup.md](docs/setup.md) | Outline |
| BigQuery schema | [docs/bigquery.md](docs/bigquery.md) | Outline |
| Design decisions | [docs/design-decisions.md](docs/design-decisions.md) | Draft |
| How AI was used | [docs/how-ai-was-used.md](docs/how-ai-was-used.md) | Updated each phase |

## How it is tested and proven

A small local Kubernetes cluster is used to test the applications and charts. The system
itself runs on Google Cloud: Terraform creates it, the evidence is captured, and Terraform
destroys it again so that it does not keep costing money. The evidence in this repository
comes from Google Cloud unless it is labelled as local testing.
