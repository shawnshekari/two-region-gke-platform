# Troubleshooting log

A running log of the real issues hit during the build. Each
entry records the date, what broke, how it was diagnosed, the fix, and what it taught.
The best issue gets written up as `docs/troubleshooting.md`, the grading deliverable,
at the end.

---

## 2026-12-28 — k3d on rootless podman: the tools node cannot mount /var/run/docker.sock

**What broke.** `k3d cluster create` failed at the first container with
`make cli opts(): making volume mountpoint for volume /var/run/docker.sock: mkdir
/var/run/docker.sock: permission denied`.

**Diagnosis.** k3d bind-mounts the container-engine socket into every node it creates.
On a rootless-podman-only machine that path does not exist, and `/var/run` is
root-owned, so podman cannot create the mountpoint. The usual docker-era fix — a sudo
symlink at `/var/run/docker.sock` — was unavailable because this machine's sudo asks
for a password.

**Fix.** k3d's own environment variables: set `DOCKER_SOCK` to the plain socket path
(`/run/user/1000/podman/podman.sock`) alongside `DOCKER_HOST`
(`unix:///run/user/1000/podman/podman.sock`). k3d then mounts the DOCKER_SOCK path
instead of assuming docker's, and the tools node started.

**Lesson.** On podman-only machines both socket variables are mandatory, not
optional — k3d's docs file DOCKER_SOCK under "advanced podman" usage, where its
failure mode makes it feel skippable. It is not.

## 2026-12-28 — k3s fatals on rootless podman: "failed to find cpuset cgroup (v2)"

**What broke.** With the socket fixed, the server container came up but k3s died at
startup with `level=fatal msg="Error: failed to find cpuset cgroup (v2)"`, and k3d's
entrypoint silently retried every three seconds forever. The node never became Ready
and `k3d cluster create` looked hung.

**Diagnosis.** This machine's user slice delegates only `cpu memory pids` — systemd
does not hand the cpuset controller to user sessions by default — and k3s v1.35.5
requires cpuset even inside rootless containers. The `KubeletInUserNamespace` feature
gate does not cover this. The retry loop was the tell: a container that is `Up` but
whose logs are a three-second error cycle is crash-looping internally, not starting.

**Fix.** A one-time sudo drop-in delegating the controllers to the user slice
(`Delegate=cpu cpuset memory pids io` in
`/etc/systemd/system/user@.service.d/delegate.conf`), then `systemctl daemon-reload`
and `systemctl restart user@1000.service`. The sudo commands were run by hand. The restart's blast radius was bigger than the
warning implied: it takes the whole user slice down with it, desktop session
included, so schedule it when a session restart is survivable. After the restart the
slice reports `cpuset cpu io memory pids`, podman.socket came back on its own since
it is enabled, no user units failed, and the cluster was recreated.

**Lesson.** Rootless Kubernetes has a checklist — socket variables, the kubelet
feature gate, cgroup delegation — and each failure mode is silent in a different way:
one fails at container creation, the other at container startup inside a retry loop
that reads like a hang.

## 2026-12-28 — Two more phase-0 findings: a taken port and traefik's shadow

**What broke.** After the cpuset fix, cluster creation still failed once with
`rootlessport listen tcp 0.0.0.0:8080: bind: address already in use`, and then the
ingress-nginx install timed out in Helm even though its controller pod was Running.

**Diagnosis.** Two separate things. First, host ports 8080 and 8081 belonged to other
long-running services on this machine, so the test's port had to move; 8082 was free. Second, k3s ships traefik as a LoadBalancer service, and its
svclb daemonset claimed host ports 80 and 443 on both nodes at cluster start.
ingress-nginx's svclb pods need those same ports and sat Pending forever, which is
what Helm's `--wait` was really waiting on. The `404 page not found` that
`localhost:8082` answered with was traefik's own — proof the port plumbing worked
all along.

**Fix.** Recreated the cluster on port 8082 and deleted traefik's Helm chart
(`kubectl delete helmchart traefik -n kube-system`); the nginx svclb pods scheduled
immediately, a Helm upgrade flipped the release to deployed, and a test app behind an
nginx Ingress served its welcome page through `localhost:8082`.

**Later decision.** ingress-nginx has since been dropped from the design, because it was
retired in March 2026. The local cluster now uses the built-in traefik, which also removes
this port conflict.

**Lesson.** On k3s the built-in ingress is not inert — it competes for the same host
ports as any ingress installed later, and a Pending daemonset hides behind a Running
deployment pod. Check every layer of the request path, not just the one you installed.

## 2026-12-28 — Service connections that worked only some of the time

**What broke.** On the first deployment, one of the two `events-api` pods never became
ready. Its log said that it could not look up the name of the database. The other pod, with
the same image and settings, worked. All the checks from phase 1 had passed.

**Diagnosis.** The failing pod was on the same node as the cluster's name service. Tests
ruled out two likely causes: connections between the nodes worked, and the failure also
happened in a namespace without any network policies. A test query then showed the real
cause. The pod sent its question to the service address, 10.43.0.10, but the answer came
from 10.42.0.2, the address of the pod behind it, so Linux discarded the answer.

Kubernetes rewrites service addresses in the node's firewall. When both pods are on the same
node, the answer takes a direct path over the node's internal bridge and skips the firewall,
so the address is never changed back. Linux normally prevents this with a setting called
`bridge-nf-call-iptables`, which is not available inside a rootless container.

This had a second effect that was more serious. Direct traffic between two pods on the same
node skipped the firewall too, so the network policies were not enforced there.

**What did not work.** Turning the same setting on for the single bridge was accepted by
Linux but changed nothing. The k3s option for a custom network file, `--flannel-cni-conf`,
was also accepted and ignored in version 1.35.5.

**Fix.** Pods on the same node may no longer talk directly. The bridge isolates them, and the
node's router answers for every pod address. All traffic now passes through the firewall,
where both the address rewriting and the network policies work. The network file is placed
where the container engine reads it first.

**Proof.** All 12 of 12 connections now succeed from each node, and `quotes-api` is refused
when it tries to reach the database. `make check` now tests service connections from every
node, and `events-api` tests its own dependencies when it starts.

**Lesson.** The phase 1 checks only tested the path from outside the cluster to a pod. They
passed because nothing had yet connected from one pod to another. A check proves only the
path that it uses, so each kind of connection needs its own.

## 2026-12-28 — A release preview that was answered by the wrong version

**What broke.** The new regression test refused the release of `events-api` 1.2.0. Its message
was "answered by 1.0.0, not 1.2.0". Customers were on 1.1.0 and were not affected.

**Diagnosis.** The free slot still held 1.0.0 from an earlier release. Kubernetes replaces pods
gradually, so the two old pods were still running and ready when the release script looked. The
script only counted ready pods. It found two, which was enough, and started the preview. That
preview checked the slot that answered, but not the version, so it passed as well.

**Fix.** The script now waits until every pod in the slot runs the settings that were installed
last. All preview answers must also come from the new version, or the release stops.

**Proof.** With 1.0.0 put back in the free slot on purpose, the same release waited for the new
pods, and all 60 preview requests were answered by 1.2.0.

**Lesson.** The earlier release tests always started with an empty slot, so they never met this
case. "Ready" is not enough. A release check has to ask which version is ready.

## 2026-12-28 — A new cluster that sometimes failed to start

**What broke.** `make up` failed with "Unable to connect to the server". The same command had
worked many times that day, and nothing about the cluster had changed.

**Diagnosis.** The k3s log showed that the main node had restarted four times and had then hung.
Each time, one part of k3s, the cloud controller, stopped because it was "forbidden" to read a
setting. The order of events explained why. k3s applies its built-in files in order of name. The
cloud controller waits for the permissions in `ccm.yaml`, but it also needs one from
`rolebindings.yaml`, which comes later. The later file is usually applied in time, but nothing
guarantees it.

**Fix.** `local/early-permissions.yaml` grants that one permission. Its name inside the cluster
starts with `00`, so k3s applies it before `ccm.yaml`.

**Proof.** In the next start, the log shows the cloud controller starting before
`rolebindings.yaml` was applied. That is the order that had failed, and the node started without
a restart.

**Lesson.** Running the command again would probably have worked, and would have hidden the
fault. A failure that comes and goes is often two things racing, and the order of events in the
log shows which two.

## 2026-12-28 — Query results that looked right but were not

**What broke.** All six BigQuery queries worked, but one showed an error rate of 13%. The test had
created about 5%. Only 3,237 of the 7,621 log lines that were sent had reached BigQuery, and the
number stopped growing. No error was reported anywhere.

**Diagnosis.** Cloud Logging itself had every line, so nothing was lost on the way in. The deciding
clue was a second export, to a log bucket. It had also received only about 43% of the lines, so the
fault was not in BigQuery. Both exports were only a few minutes old. The most likely reason is that
a new export does not reach all of Google's servers at the same moment.

**Proof.** The same lines were sent again 15 minutes after the exports were created, and 7,611 of them
arrived within 7 seconds. Later, the table was deleted to start clean, and the new table missed
lines in the same way until it was a few minutes old.

**Fix.** Each sample line now has a fixed ID, so it can be sent again without being counted twice.
In the end all 7,621 lines arrived, and the totals match the original files.

**Lesson.** A query that runs and returns believable numbers proves nothing about missing data.
Compare the number of rows with the source before trusting a dashboard.

## 2026-12-28 — The first session in Google Cloud

Six faults appeared during the first real session. [The page about that session](first-cloud-session.md)
describes the evidence and the diagnosis of each one. This is the short version.

| What broke | Cause | Fix | Lesson |
|---|---|---|---|
| Images could not be signed | Google's command had changed, and our script hid the error message | It uses the current command and shows the message | Never hide the error of a command that can fail |
| Nothing could be installed in the new clusters | They started without machines | They start with machines, and the script waits for them | "Created" does not mean "ready" |
| The public address did not work for 36 minutes | Google's gateway controller had stopped. We do not know why. | The feature was switched off and on again | Check each step of the path, and look for the part that has gone silent |
| 120 errors used up the error budget | The release script tested a new version before Google had connected it | It asks Google first | Tests that use the public address count like customers |
| Release steps passed without testing the new version | Google moves traffic in minutes, and the script waited one minute | A step counts only when the new version answers its share | A check must prove that it tested the right thing |
| The teardown could not see what was left | A search pattern without quotation marks made Google's command crash | The pattern is fixed, and a test rejects the mistake | A stand-in that accepts everything hides faults |

Two problems are not solved yet: the likely but unproven cause of one crash, and too many slow responses.
