# Architecture

This is the Google Cloud design. Terraform created it once, on 2026-12-28, for about two hours. Not
every part was tested in that time, and [the last section](#what-was-tested-and-what-was-only-designed)
says which.

![Two GKE clusters behind one global address, with one shared database](images/architecture.svg)

<details>
<summary>The same design as a Mermaid diagram</summary>

```mermaid
flowchart TB
    customer["Customer"]
    dns["Cloud DNS"]

    subgraph edge["Google global edge"]
        lb["Global external HTTPS load balancer<br/>TLS ends here"]
        armor["Cloud Armor<br/>WAF rules and rate limit"]
    end

    subgraph vpc["VPC with private nodes and Cloud NAT"]
        subgraph primary["Primary GKE cluster, us-central1"]
            quotes1["quotes-api<br/>2 to 4 pods"]
            events1["events-api<br/>2 to 4 pods"]
        end
        subgraph secondary["Secondary GKE cluster, us-east1"]
            quotes2["quotes-api<br/>2 to 4 pods"]
            events2["events-api<br/>2 to 4 pods"]
        end
    end

    sql[("Cloud SQL for PostgreSQL<br/>private IP, backups")]

    subgraph observability["Observability"]
        logging["Cloud Logging"]
        bigquery[("BigQuery")]
        monitoring["Cloud Monitoring"]
        apm["Cloud Trace, Profiler<br/>and Error Reporting"]
        grafana["Grafana Cloud"]
    end

    customer -->|"1. look up the name"| dns
    customer -->|"2. HTTPS request"| lb
    lb --- armor
    lb -->|"3. nearest healthy cluster"| primary
    lb -->|"3. nearest healthy cluster"| secondary
    events1 --> quotes1
    events2 --> quotes2
    events1 --> sql
    events2 --> sql
    primary --> logging
    secondary --> logging
    primary --> monitoring
    secondary --> monitoring
    primary --> apm
    secondary --> apm
    logging -->|"log sink"| bigquery
    bigquery --> grafana
    monitoring --> grafana
```

</details>

## How a request travels

1. **DNS.** Cloud DNS turns the site name into the load balancer's single global IP.
2. **Edge.** The load balancer ends the TLS connection, and Cloud Armor checks the request.
3. **Cluster choice.** The load balancer sends the request to the nearest healthy cluster.
   If one cluster stops passing its health checks, the other receives all the traffic.
4. **Pod.** The load balancer sends traffic directly to healthy pods through network
   endpoint groups, so there is no separate ingress controller to run or patch.
5. **Application.** `events-api` reads and writes one shared database. Both clusters
   therefore return the same data, whichever one answers.
6. **Response.** The answer returns by the same path, and logs, metrics and traces are
   recorded along the way.

## How a new version is released

Each application has a `blue` and a `green` slot in both clusters. The new version is
installed in the idle slot, first in the secondary cluster and then in the primary. A
regression test must pass before customers can reach it. The load
balancer then moves traffic to it in steps. The old version keeps running for 30 minutes, so
a rollback is one change.

## Known limits

- The database runs in the primary region. If that whole region is lost, a replica in the
  other region has to be promoted by hand.
- The load balancer is configured from the primary cluster. If that cluster is lost,
  traffic keeps flowing, but routes cannot be changed until it is restored.
- `events-api` is slower in the second region, because the database is in the first one. Its requests
  there took more than 100 ms, which misses the service target.

## What was tested, and what was only designed

The assignment does not ask for a live test. We ran one session in Google Cloud anyway, and then chose
not to pay for more. This list is meant to leave no doubt about which claims have been proven.

**Tested in Google Cloud** ([evidence](first-cloud-session.md))

- Terraform creates the whole platform, and it can be removed completely.
- Both applications answer at one public HTTPS address, from two clusters.
- Requests go to the nearest region.
- Autoscaling adds pods under load.
- A release moves traffic from blue to green without a failed customer request.
- The firewall blocks known attacks, and `events-api` refuses requests without a key.
- The cluster refuses images that we did not sign.
- Logs reach BigQuery, and the uptime alert arrives by email.

**Tested only on the local cluster**

- Going back to the previous version, and refusing a bad version before customers see it.
- The corrected release steps, which wait until the new version gets its share of the traffic.
- Network policies that keep `quotes-api` away from the database.
- The limits of the application's database account.

**Designed and written, but not tested**

| Part | Where it is written | What we expect |
|---|---|---|
| Failover to the other cluster | Multi-cluster Gateway in `terraform/platform/fleet.tf` and `deploy/charts` | The load balancer moves the traffic in about one minute |
| Failover to a standby database | `database_standby` in `terraform/platform/database.tf` | One to two minutes without writes |
| Promotion of the database in the second region | `database_replica`, and [a runbook](runbooks.md#regional-database-promotion) | About 30 minutes, by hand |
| Restoring the database to an earlier moment | Backups and point-in-time recovery, switched on | 30 to 60 minutes |
| Alerts on the error budget | `terraform/foundation/service_targets.tf` | An email when the budget is used too quickly |
| A real domain name with a certificate from Google | `domain_name` in `terraform/platform/public_address.tf` | Replaces the self-signed certificate |
| Clusters across several zones, and separate system nodes | `regional_clusters` and `system_node_pool` | Survives the loss of a zone |

**All recovery times are estimates.** None of them has been measured. Before real customers depended on
this system, we would test each row of that table.
