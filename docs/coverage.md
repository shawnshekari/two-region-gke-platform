# Where each part of the assignment is covered

This page follows the order of Schwab's brief, so that both can be read side by side. The brief itself is not
published here, because it belongs to Schwab.

- **Tested**: it ran in Google Cloud on 2026-12-28.
- **Written**: the code or configuration is complete, but that part was not tested in Google Cloud.
- **Explained**: not built. The reason is given.
- **Done**: a document or file that is finished.

## The four assessed items

| Item | State | Where |
|---|---|---|
| Working cluster with an accessible application endpoint | Tested | [The first cloud session](first-cloud-session.md) |
| Screenshot or export of the Grafana dashboard | Done, both | [The dashboard](dashboard.md) and [its export](../dashboards/two-region-gke.json) |
| Sample BigQuery queries that show log analysis | Tested | [Queries](../queries/) and [their results](../queries/results/) |
| Troubleshooting scenario | Tested | [What broke, and how we found out](first-cloud-session.md#what-broke-and-how-we-found-out) |

## 1. Project structure and governance

| Item | State | Where |
|---|---|---|
| Folder and project | Written, off by default | [modules/project](../terraform/modules/project/main.tf). We used an existing project. |
| Roles for Dev, Ops, SRE and CI/CD | CI/CD tested, the others written | [access.tf](../terraform/foundation/access.tf) |
| VPC with separate subnets for GKE, load balancers and operations | Tested | [network.tf](../terraform/platform/network.tf) |
| Central logging and monitoring | Tested | [logs.tf](../terraform/foundation/logs.tf) |
| Shared VPC (optional) | Explained | [What was left out](design-decisions.md#what-was-left-out-and-when-we-would-add-it) |
| Private access to Google's services, Cloud NAT and firewall rules | Tested | [network.tf](../terraform/platform/network.tf) |

## 2. The two clusters

| Item | State | Where |
|---|---|---|
| Two GKE Standard clusters, in us-central1 and us-east1, with the same configuration | Tested | [clusters.tf](../terraform/platform/clusters.tf) |
| General node pool | Tested | [clusters.tf](../terraform/platform/clusters.tf) |
| Separate system node pool (optional) | Written, off by default | [clusters.tf](../terraform/platform/clusters.tf) |
| VPC-native, with a subnet for each cluster | Tested | [network.tf](../terraform/platform/network.tf) |
| Cloud DNS | Written, needs a domain name | [public_address.tf](../terraform/platform/public_address.tf) |
| Internal load balancers between services | Explained | [What was left out](design-decisions.md#what-was-left-out-and-when-we-would-add-it). Their subnets exist. |

## 3. Applications and traffic

| Item | State | Where |
|---|---|---|
| Two web applications in both clusters, each with several pods | Tested | [apps](../apps/) and [charts](../deploy/charts/) |
| Settings and secrets | Tested | Settings come from the Helm values and a [ConfigMap](../deploy/values/quotes-api.yaml). Secrets come from [Secret Manager](../terraform/platform/secrets.tf). |
| Horizontal autoscaling | Tested, adding pods | [autoscaling.yaml](../deploy/charts/web-service/templates/autoscaling.yaml) |
| One global HTTPS load balancer with multi-cluster Services | Tested | [fleet.tf](../terraform/platform/fleet.tf) and [public-gateway](../deploy/charts/public-gateway/) |
| Requests go to the nearest healthy cluster | Tested | [The first cloud session](first-cloud-session.md#what-the-pictures-prove) |
| Failover when a cluster is lost | Written | [What was only designed](architecture.md#what-was-tested-and-what-was-only-designed) |
| Blue/green releases | Tested | [release.sh](../scripts/release.sh) |
| Service mesh (optional) | Explained | [What was left out](design-decisions.md#what-was-left-out-and-when-we-would-add-it) |

## 4. The path of a request

| Item | State | Where |
|---|---|---|
| All six steps, from DNS to the response | Tested, except DNS | [How a request travels](architecture.md#how-a-request-travels) |
| Cloud Armor firewall | Tested | [public_address.tf](../terraform/platform/public_address.tf) |

## 5. Observability

| Item | State | Where |
|---|---|---|
| Logs of the applications, clusters and load balancer in BigQuery | Tested | [logs.tf](../terraform/foundation/logs.tf) and [bigquery.md](bigquery.md) |
| Metrics of pods, nodes, autoscaling and the load balancer | Tested | [The first cloud session](first-cloud-session.md) |
| Cloud-hosted Grafana dashboard with four panels: error rate, restarts, response time and resources | Done, in Grafana Cloud | [The dashboard](dashboard.md) |
| Cloud Trace across both services, with the time of each step | Tested | [Picture](first-cloud-session.md#what-the-pictures-prove) and [telemetry.py](../apps/service-common/src/service_common/telemetry.py) |
| Cloud Profiler | Tested, and [suspected of causing a crash](first-cloud-session.md#2-one-pod-crashed) | [telemetry.py](../apps/service-common/src/service_common/telemetry.py) |
| Error Reporting | Tested with sample errors | [telemetry.py](../apps/service-common/src/service_common/telemetry.py) |
| Uptime check (optional) | Tested | [alerts.tf](../terraform/platform/alerts.tf) |
| Service targets with an error budget (our addition) | Targets tested, alerts written | [service_targets.tf](../terraform/foundation/service_targets.tf) |
| Managed Prometheus (optional) | Explained | [What was left out](design-decisions.md#what-was-left-out-and-when-we-would-add-it) |

## 6. High availability and disaster recovery

| Item | State | Where |
|---|---|---|
| Two clusters in two regions | Tested | [clusters.tf](../terraform/platform/clusters.tf) |
| Automatic failover | Written | [What was only designed](architecture.md#what-was-tested-and-what-was-only-designed) |
| Cloud SQL standby, and a replica in the second region | Written, off by default | [database.tf](../terraform/platform/database.tf) |
| Automated database backups and point-in-time recovery | Switched on. Restoring was not tested. | [database.tf](../terraform/platform/database.tf) |
| Backups of the clusters and images | Explained | [What was left out](design-decisions.md#what-was-left-out-and-when-we-would-add-it) |

## 7. Security

| Item | State | Where |
|---|---|---|
| Workload Identity and private clusters | Tested | [clusters.tf](../terraform/platform/clusters.tf) |
| Secret Manager | Tested | [secrets.tf](../terraform/platform/secrets.tf) |
| Cloud Armor rules | Tested | [public_address.tf](../terraform/platform/public_address.tf) |
| Binary Authorization | Tested | [clusters.tf](../terraform/platform/clusters.tf) |

## 8. Deliverables

| Item | State | Where |
|---|---|---|
| Terraform for the entire setup | Tested | [terraform](../terraform/) |
| Architecture diagram | Done | [architecture.md](architecture.md) |
| Step-by-step setup instructions | Done | [setup.md](setup.md) |
| BigQuery schema and the queries used in Grafana | Done | [bigquery.md](bigquery.md) and [queries/dashboard](../queries/dashboard/) |
| Design decisions and reasons | Done | [design-decisions.md](design-decisions.md) |
