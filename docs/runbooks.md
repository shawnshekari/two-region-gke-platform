# Runbooks

Short instructions for the engineer on call. The table shows which one belongs to
each alert.

**Most of them have not been tried in Google Cloud.** The last column says so, because a runbook that
nobody has followed is only a plan.

| Alert or symptom | Runbook | Tried in Google Cloud? |
|---|---|---|
| Error budget: fast burn or slow burn | [A bad release](#a-bad-release) | No, only on the local cluster |
| The public address does not answer | [Loss of a cluster](#loss-of-a-cluster) | No |
| The public address never starts to work | [The public address never starts to work](#the-public-address-never-starts-to-work) | Yes, on 2026-12-28 |
| `events-api` has errors, `quotes-api` does not | [Database failure](#database-failure) | No |
| The database replica is more than one minute behind | [Regional database promotion](#regional-database-promotion) | No |

## Before you start

You need the access of the Ops or SRE role, and a computer whose address may reach the clusters
(`admin_networks` in Terraform). Set these once:

```
export KUBECONFIG=session/clusters.kubeconfig TARGET=cloud PROJECT=your-project-id
```

The clusters are called `apps-us-central1` (primary) and `apps-us-east1` (secondary).

**First find out what the failure has in common.** Is it one application, one version, one cluster, or
everything? Queries `01_errors_by_version` and `06_requests_by_cluster` answer that. New log lines
usually arrive in BigQuery within seconds.

## A bad release

**When:** errors start during or shortly after a release, and only the new version has them.

1. Go back to the previous version. It is still running, so nothing has to be installed.

   ```
   scripts/rollback.sh quotes-api
   ```

2. **Allow about five minutes.** Google needed three to four minutes to start moving traffic, and about
   three more to finish. Errors continue for that long. Do not run the script again in the meantime.
3. Confirm with query `01_errors_by_version` that the old slot answers everything.
4. Keep the bad version installed until you know the cause. Remove it later with
   `scripts/remove_old_version.sh quotes-api`.

**If there is no previous version,** the script says so and changes nothing. Release the last good version
again with `scripts/release.sh`.

**If there was no release,** look at query `05_warnings_and_errors` and at Error Reporting. A burst of
`failed_to_connect_to_backend` in the load balancer's log means that a pod has disappeared. Check for
restarts:

```
kubectl --context apps-us-central1 -n apps get pods
kubectl --context apps-us-central1 -n apps logs POD --previous
```

Exit code 139 is a crash inside Python or one of its extensions. The machine's log names the file.

## Loss of a cluster

**When:** Google's test requests fail from more than one place, or one cluster stops answering.

The load balancer moves traffic to the healthy cluster by itself. Your job is to confirm that, and to make
sure that the remaining cluster can carry the load.

1. Ask Google which pods it considers healthy. Repeat this for each name in the list.

   ```
   gcloud compute backend-services list --project "$PROJECT" --global --format='value(name)'
   gcloud compute backend-services get-health NAME --project "$PROJECT" --global
   ```

2. **If neither cluster has healthy pods,** the cause is not a lost cluster. Look for a bad release first,
   and then for a problem with the database.
3. If one cluster is healthy, add pods there before autoscaling has to react. The live slot is blue or
   green.

   ```
   helm --kube-context apps-us-east1 -n apps upgrade quotes-api-blue deploy/charts/web-service \
     --reuse-values --set autoscaling.minReplicas=4
   ```

4. Confirm with query `06_requests_by_cluster` that the other cluster now answers everything.
5. Find out why the cluster failed before you send traffic back.

**Know these limits**

- `events-api` is slower in us-east1, because the database is in us-central1. Reading events took about 143 ms
  there, so expect the response time target to be missed.
- The gateway is controlled from us-central1. While that cluster is down, traffic keeps flowing, but
  **nobody can change routes, so no release and no rollback is possible.**
- If the whole region us-central1 is lost, the database is lost as well. Continue with
  [Regional database promotion](#regional-database-promotion).

## The public address never starts to work

**When:** the applications are healthy, but the address does not answer 15 minutes after a new
installation.

1. Check whether Google has accepted the gateway. `PROGRAMMED` must be `True`.

   ```
   kubectl --context apps-us-central1 get gateway --all-namespaces
   ```

2. Check whether the load balancer exists. Its parts have names that start with `gkemcg1-`.

   ```
   gcloud compute forwarding-rules list --project "$PROJECT"
   ```

3. If the gateway is not programmed, no part exists and the gateway's events have stopped, Google's
   controller has stopped working. **Continue only if no traffic depends on this gateway,** because the next
   step removes the public entrance.
4. Switch the feature off and let Terraform create it again. The plan must show one item to add and
   nothing else.

   ```
   gcloud container fleet ingress disable --force --project "$PROJECT"
   terraform -chdir=terraform/platform plan
   ```

5. If the old gateway cannot be deleted, it is waiting for the stopped controller. Remove its finalizer, but
   only after step 2 has shown that no part of the load balancer exists. Otherwise those parts stay behind
   and cost money.
6. Install the gateway again. On 2026-12-28, the address worked ten minutes after the feature had been
   switched off.

If this happens while customers use the address, do not follow these steps. Open a case with Google.

## Database failure

**When:** `events-api` answers with errors, and `quotes-api` works. Only `events-api` uses the database.

1. Check the state of the database.

   ```
   gcloud sql instances list --project "$PROJECT"
   gcloud sql operations list --instance INSTANCE --project "$PROJECT" --limit 5
   ```

2. **With a standby** (`database_standby = true`), Cloud SQL switches by itself, in one to two minutes. The
   address stays the same, and the applications replace their broken connections. Wait and confirm.
3. **Without a standby**, the database has to be repaired by Google or restored from a backup, which can take
   an hour or more. Restore into a new instance, and never over the old one.
4. When it works again, confirm that new events can be stored and that old ones are still there.

To test the switch on purpose: `gcloud sql instances failover INSTANCE --project "$PROJECT"`.

## Regional database promotion

**When:** the region of the primary database is lost and will not come back soon. **This cannot be undone.**
Everything that the replica has not received is lost.

**If only the replica delay alert has fired,** do not promote anything. Customers are not affected yet. Look
for a large number of writes or a problem with the network between the regions. The delay is how much data
would be lost if the region failed now.

1. **Get a decision.** The person responsible for the service decides, because data can be lost. Write down the
   replica delay at this moment.
2. **Make sure that nobody writes to the old database.** Two databases that both accept events cannot be
   merged later. If the old cluster still answers, stop `events-api` there. Autoscaling must be removed first,
   because it would start the pods again. Do this for both slots.

   ```
   kubectl --context apps-us-central1 -n apps delete hpa events-api-blue events-api-green --ignore-not-found
   kubectl --context apps-us-central1 -n apps scale deployment -l app.kubernetes.io/name=events-api --replicas=0
   ```

3. Promote the replica, and note its private address.

   ```
   gcloud sql instances promote-replica REPLICA --project "$PROJECT"
   gcloud sql instances describe REPLICA --project "$PROJECT" --format='value(ipAddresses[0].ipAddress)'
   ```

4. Point `events-api` in the healthy cluster at it, in the live slot.

   ```
   helm --kube-context apps-us-east1 -n apps upgrade events-api-blue deploy/charts/web-service --reuse-values \
     --set-string settings.DATABASE_HOST=ADDRESS --set-string migrations.settings.DATABASE_HOST=ADDRESS
   ```

5. Store an event and read it again.
6. **Do not run Terraform** until its settings describe the new situation. It would try to restore the old one.

Our estimate for all of this is about 30 minutes. It has not been measured.

## Messages that look bad but are harmless

| Message | Why it can be ignored |
|---|---|
| `Startup probe failed: connection refused`, a few times when a pod starts | Kubernetes asks before the application is ready. It is a problem only if it continues for more than about a minute. |
| `network is not ready` while a cluster starts | The network of a new machine starts last. |
| `httplib2 transport does not support per-request timeout` | A note from a library that talks to Google's services. It is not about customer requests. |
| `The CPU load endpoint is on` | This is on purpose in test deployments. **It must not appear in production.** |
