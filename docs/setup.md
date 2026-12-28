# Setup

To be completed once the deployment has been carried out from these steps. It will cover:

1. **Before you start:** the tools and versions, the permissions, and the expected cost.
2. **Foundation:** configure and apply `terraform/foundation`, then push the images.
3. **Platform:** configure and apply `terraform/platform`.
4. **Applications:** deploy both applications to both clusters and create the Gateway.
5. **Checks:** confirm the endpoint, failover, the BigQuery queries and the dashboard, with
   the expected result of each step.
6. **Teardown:** delete the Gateway first, wait for its load balancer to disappear, destroy
   the platform, and check that nothing billable is left.
7. **Local testing (optional):** `make up` and `make down`.
