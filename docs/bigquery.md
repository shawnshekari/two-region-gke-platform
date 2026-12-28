# BigQuery

To be completed once real logs have been exported.

Logs arrive through a Cloud Logging sink, which creates the tables and their columns.
There is no custom loading script. This document will contain:

- the dataset, its tables and the columns that the queries use
- which logs are exported: application logs, GKE control plane and node logs, load balancer
  and Cloud Armor logs, Cloud SQL logs, denied network connections, and the audit log of
  administrator changes
- each sample query, the question it answers, and its result
- which queries the Grafana dashboard uses
