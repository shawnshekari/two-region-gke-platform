# BigQuery

Cloud Logging copies the logs that we analyse into one BigQuery dataset, `platform_logs`. It
creates the tables and their columns itself, so there is no loading script to maintain. The
exports are defined in `terraform/foundation/logs.tf`.

## What is exported

| Export | What it contains |
|---|---|
| `applications` | Everything that `quotes-api` and `events-api` log |
| `clusters` | GKE control plane, nodes and Kubernetes events, such as autoscaling |
| `load-balancer` | Every public request, and what Cloud Armor decided about it |
| `database` | Cloud SQL logs |
| `denied-connections` | Connections that a network policy refused |
| `administrator-changes` | The audit log: who changed what, and what a policy refused |

Tables are divided by day, so that a query reads only the days that it needs. Rows are deleted
after 90 days, which is a setting.

## The main table

Container logs arrive in the table `stdout`. These are the columns that the queries use:

| Column | Type | Meaning |
|---|---|---|
| `timestamp` | TIMESTAMP | When the line was written. The table is divided by this column. |
| `insertId` | STRING | ID of the line, used to remove duplicates |
| `severity` | STRING | INFO, WARNING, ERROR or CRITICAL |
| `resource.labels.cluster_name` | STRING | The cluster that the line came from |
| `jsonPayload.kind` | STRING | `request`, `startup_check`, `unknown_symbol` or `refused_test_transaction` |
| `jsonPayload.service`, `version`, `release_slot` | STRING | What was running |
| `jsonPayload.method`, `route` | STRING | The request, with the address as a pattern such as `/quote/{symbol}` |
| `jsonPayload.status`, `duration_ms` | FLOAT | The result, and how long it took |
| `jsonPayload.symbol` | STRING | The ticker, when a line is about one |
| `jsonPayload.request_id`, `trace_id` | STRING | Connects the lines of one request across both services |
| `jsonPayload.test_transaction` | BOOLEAN | Whether the regression test sent the request |
| `jsonPayload.stack_trace` | STRING | The full error, when there is one |

A column appears when the first line that uses it arrives.

## The queries

They are in `queries/`, and each one starts with the question that it answers. To run them all and
save the results: `scripts/run_queries.sh PROJECT_ID`.

| Query | Question |
|---|---|
| `01_errors_by_version` | Which version is failing? |
| `02_response_time_by_route` | How fast are the answers, compared with the 100 ms target? |
| `03_unknown_tickers` | Which tickers do callers ask for that we do not have? |
| `04_refused_requests` | What are we refusing, and why? |
| `05_warnings_and_errors` | What went wrong most often? |
| `06_requests_by_cluster` | Which cluster answered, minute by minute? |

**The results come from the first session on GKE,** on 2026-12-28, with
[generated traffic](first-cloud-session.md). They also contain a small number of older test lines:
versions 1.0.0 and 1.1.0, the 85 errors, and all unknown tickers except `ZZZZ`. Those came from the
local test cluster and were sent through the real export before any GKE cluster existed.

The two BigQuery panels of the [Grafana dashboard](../dashboards/two-region-gke.json) have their own queries
in `queries/dashboard/`. The error rate reads the load balancer's log, in the table `requests`, because a
request that never reaches a pod is in no other log. `$__timeFilter` stands for the time range that is
chosen in Grafana.

## Two things to know about exported logs

- **A line can arrive twice.** Google
  [documents this](https://docs.cloud.google.com/logging/docs/export/troubleshoot). Every query
  therefore keeps one copy of each line. Without that, the numbers would be wrong.
- **A new export or table misses lines at first.** In the first minutes, more than half of our lines
  did not arrive, and there was no error. Later, nearly all of them arrived within seconds. For
  evidence, the export must therefore exist well before the test starts, and the number of rows
  must be compared with the source. Alerts use Cloud Monitoring and do not depend on BigQuery.
