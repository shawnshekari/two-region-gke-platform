# Setup

To be completed once the deployment has been carried out from these steps. It will cover:

1. **Before you start:** the tools and versions, the permissions, and the expected cost.
2. **Foundation:** see "Foundation" below, then push the images.
3. **Platform:** configure and apply `terraform/platform`.
4. **Applications:** deploy both applications to both clusters and create the Gateway.
5. **Checks:** confirm the endpoint, failover, the BigQuery queries and the dashboard, with
   the expected result of each step.
6. **Teardown:** delete the Gateway first, wait for its load balancer to disappear, destroy
   the platform, and check that nothing billable is left.
7. **Local testing (optional):** `make up` and `make down`.

## Foundation

You need Terraform 1.9 or later, the gcloud command, and a project with billing that you own.

1. Switch on the two services that Terraform itself needs. It uses them to read the project and
   the budget, so it cannot switch them on by itself.

   ```
   gcloud services enable cloudresourcemanager.googleapis.com billingbudgets.googleapis.com \
     --project PROJECT_ID
   ```

2. Copy `terraform/foundation/terraform.tfvars.example` to `terraform.tfvars` in the same folder
   and fill it in. Git ignores the copy.
3. Sign in for this terminal only. The token expires after an hour, and no key is stored.

   ```
   export GOOGLE_OAUTH_ACCESS_TOKEN="$(gcloud auth print-access-token)"
   ```

4. Create the plan, read it, and then apply exactly that plan.

   ```
   cd terraform/foundation
   terraform init
   terraform plan -out=foundation.tfplan
   terraform apply foundation.tfplan
   ```

5. Upload the images as the CI/CD account. Only that role may do it.

   ```
   gcloud auth print-access-token \
     --impersonate-service-account=role-ci-cd@PROJECT_ID.iam.gserviceaccount.com |
     podman login -u oauth2accesstoken --password-stdin us-docker.pkg.dev
   podman push localhost/quotes-api:1.0.0 us-docker.pkg.dev/PROJECT_ID/applications/quotes-api:1.0.0
   podman push localhost/events-api:1.0.0 us-docker.pkg.dev/PROJECT_ID/applications/events-api:1.0.0
   ```

6. Optional: test the log export before any cluster exists. Wait about five minutes after step 4,
   because a new export misses lines at first. Sending the same lines again is safe, so repeat
   this step if some are missing.

   ```
   export KUBECONFIG=local/schwab-test.kubeconfig
   kubectl -n apps logs -l app.kubernetes.io/name=quotes-api --tail=-1 |
     scripts/send_sample_logs.py --project PROJECT_ID --application quotes-api
   scripts/run_queries.sh PROJECT_ID
   ```

Terraform keeps its record of what it created (the state) in a file on this computer. That is
enough for one person. A team would keep it in a Cloud Storage bucket with versioning, so that
everyone shares one record and two people cannot change things at the same time.
