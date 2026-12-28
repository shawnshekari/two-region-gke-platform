# Local test environment

This cluster is only for testing. It catches application and Helm chart mistakes before
anything is deployed to Google Cloud, and nothing in it is presented as the final system.

## What it runs

One two-node k3s cluster, created by k3d and running in rootless podman containers. It
hosts both applications and one shared Postgres database, and is reached at
`localhost:8082`. Traefik, which ships with k3s, handles traffic through the same Gateway
API that is used on GKE.

| Tool | Version tested |
|---|---|
| podman | 4.9.3, rootless |
| k3d | 5.9.0 |
| k3s | 1.35.5 |
| kubectl | 1.35.6 |
| Helm | 3.21.3 |

## Using it

| Command | What it does |
|---|---|
| `make up` | Creates the cluster, the Gateway and Postgres. Running it again keeps the cluster. |
| `make check` | Proves that the nodes, metrics, Gateway path and database work |
| `make down` | Deletes the cluster and all of its data |

You need podman, k3d, kubectl, jq, curl and openssl. The scripts stop with a clear message
if something is missing or if port 8082 is already in use.

The cluster has its own kubectl settings file, `local/schwab-test.kubeconfig`. Your normal
kubectl settings are never read or changed, so a local test cannot reach a real cluster by
accident. The database password is random and is created with each new cluster.

## Differences from Google Cloud

| Part | Local | Google Cloud |
|---|---|---|
| Clusters | One | Two, in two regions |
| Database | Postgres pod | Cloud SQL for PostgreSQL |
| Traffic | Traefik | Global HTTPS load balancer |
| Passwords | Kubernetes Secret | Secret Manager |
| Logs, metrics and traces | Printed to the console | Google Cloud and Grafana Cloud |

## Settings that rootless podman needs

The scripts apply the second and third settings for you. The first and fourth are one-time
steps on a new machine.

1. **The podman socket.** Run `systemctl --user enable --now podman.socket`.
2. **`DOCKER_HOST` and `DOCKER_SOCK`.** Both must point at podman's socket. Without the
   second one, k3d tries to use `/var/run/docker.sock`, which rootless podman is not allowed
   to create.
3. **The kubelet setting.** `KubeletInUserNamespace=true` is set in
   `local/k3d-cluster.yaml`, because the kubelet runs in a container without root access.
4. **The cpuset controller.** k3s stops at startup if systemd has not delegated `cpuset` to
   the user session. The fix is a file at `/etc/systemd/system/user@.service.d/delegate.conf`
   with a `[Service]` section containing `Delegate=cpu cpuset memory pids io`. Restarting
   the user service to apply it also ends the desktop session.
