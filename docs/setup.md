# Setup

These steps create the whole platform in your own Google Cloud project.

| Step | Time | Cost |
|---|---|---|
| [Foundation](#foundation): access, images, logs and service targets | About 15 minutes | Pennies |
| [A session](#a-session): clusters, database, load balancer and applications | About 30 minutes | $0.66 to $1.00 an hour |
| [Checks](#checks) | About 15 minutes | |
| [The Grafana dashboard](#the-grafana-dashboard) | About 10 minutes | Free |

The times are estimates. To test the applications without Google Cloud, use the
[local cluster](local-environment.md).

## Before you start

You need a Google Cloud project with billing that you own, and these tools on Linux:

| Tool | Version we used |
|---|---|
| Terraform | 1.17.3 (1.11 or later is needed) |
| Google Cloud CLI, with `gke-gcloud-auth-plugin` | 578.0.0 |
| kubectl | 1.35.6 |
| Helm | 3.21.3 |
| podman | 4.9.3 |
| jq and Python 3 | 3.12.3 for Python |

## Foundation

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

5. Build, upload and sign the images. The script does this as the CI/CD account, because only
   that role may do it. The clusters refuse images that are not signed.

   ```
   scripts/publish_images.sh 1.0.1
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

## A session

The platform costs from $0.66 to $1.00 an hour, calculated from Google's price list on 2026-12-28.
It therefore only exists while we work with it.

1. Copy `terraform/platform/terraform.tfvars.example` to `terraform.tfvars` in the same folder, and
   enter the public address of your computer. Only that address can manage the clusters.
2. Run `loginctl enable-linger` once, so that timers keep running when you log out.
3. Start the session. The script shows what it will create and waits until you type the name of the
   project. It then plans the teardown, creates everything, installs both applications and runs the
   regression test.

   ```
   scripts/session_start.sh 1.0.1
   ```

4. Use the same scripts as on the local cluster, with `TARGET=cloud` in front of them:

   ```
   TARGET=cloud scripts/release.sh quotes-api 1.1.0
   TARGET=cloud scripts/rollback.sh quotes-api
   ```

5. End the session. This deletes everything except the foundation, and then proves it with 22
   searches for leftovers.

   ```
   scripts/session_stop.sh
   ```

If you forget step 5, a timer on your computer does it after six hours, and repeats it every 15
minutes if it fails. The computer has to stay on and awake. If it was off, the teardown runs when it
starts again, and the platform costs money until then.

Terraform keeps its record of what it created (the state) in a file on this computer. That is
enough for one person. A team would keep it in a Cloud Storage bucket with versioning, so that
everyone shares one record and two people cannot change things at the same time.

## Checks

Run these while a session is running. `ADDRESS` is the public address that the start script shows.

| Check | Command | What you should see |
|---|---|---|
| The application answers | `curl -i --cacert session/certificate.pem https://ADDRESS/quote/SCHW` | A price. The header `x-served-by-cluster` names the cluster that answered. |
| Access is refused without a key | `curl --cacert session/certificate.pem https://ADDRESS/events` | An answer with the status 401 |
| All answers are correct | `TARGET=cloud scripts/check_regression.sh` | 34 checks pass for `quotes-api`, and 2 for `events-api` |
| Both clusters have healthy pods | `kubectl --context apps-us-east1 -n apps get pods`, and the same for `apps-us-central1` | Every pod is `Running` and ready |
| Logs reach BigQuery | `scripts/run_queries.sh PROJECT_ID` | Six queries return rows. Wait ten minutes after the first traffic. |
| Nothing is left after the teardown | `scripts/check_leftovers.sh` | 22 searches find nothing |

If the address does not answer after 15 minutes, follow
[this runbook](runbooks.md#the-public-address-never-starts-to-work).

## The Grafana dashboard

Grafana Cloud reads the stored logs and metrics, so this also works after a session has ended.

1. Create a key for the read-only account that the foundation contains. Git ignores this file.

   ```
   gcloud iam service-accounts keys create session/grafana-key.json \
     --iam-account grafana-reader@PROJECT_ID.iam.gserviceaccount.com
   ```

2. In Grafana Cloud, install the plugin **Google BigQuery**. **Google Cloud Monitoring** is already there.
3. Under **Connections > Data sources**, add both. Choose **Google JWT File** as the authentication and
   upload the key. **Save & test** must succeed for each.
4. Under **Dashboards > New > Import**, upload `dashboards/two-region-gke.json`. Choose the two data sources
   and enter the project ID.
5. The dashboard opens at the time of our own session. Choose another time range for yours.
6. Delete the key when you no longer need it. `KEY_ID` is the value of `private_key_id` in the file.

   ```
   gcloud iam service-accounts keys delete KEY_ID \
     --iam-account grafana-reader@PROJECT_ID.iam.gserviceaccount.com
   ```
