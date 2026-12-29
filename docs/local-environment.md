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
| `make check` | Proves that the nodes, metrics, Gateway path, database and service connections work |
| `make test` | Checks the code style and runs the application tests |
| `make check-config` | Checks the scripts, Helm charts, GitHub workflow and libraries |
| `make check-terraform` | Checks the Terraform code without signing in to Google Cloud |
| `make deploy` | Builds both applications and installs them |
| `make regression` | Proves that the live versions still give the expected answers |
| `make check-apps` | Proves the access rules, shared data and autoscaling |
| `make check-release VERSION=1.1.0` | Releases and rolls back both applications under steady traffic |
| `make down` | Deletes the cluster and all of its data |

You need podman, k3d, kubectl, Helm, jq, curl, openssl, Python 3 and uv.
The scripts stop with a clear message if something is missing or if port 8082 is already in
use.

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

The first and fourth are one-time steps on a new machine. The scripts take care of the rest.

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
5. **Traffic between pods on one node.** In a rootless container, Linux does not apply its
   firewall rules to pods that talk directly over the node's internal bridge. Service
   addresses fail some of the time, and network policies are not enforced. The files
   `local/node-network.sh` and `local/pod-network.conflist` send this traffic through the
   node's router instead, where both work.
6. **A startup race inside k3s.** Part of k3s can start before it has its permissions, which
   makes a new cluster fail now and then. `local/early-permissions.yaml` prevents this. It is
   not related to podman.
