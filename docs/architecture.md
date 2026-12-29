# Architecture

This is the Google Cloud design. It is a draft until the Terraform has been applied, and
it will then be corrected to match what was really built.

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
