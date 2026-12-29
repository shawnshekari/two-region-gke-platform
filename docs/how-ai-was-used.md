# How AI was used

AI agents did most of the drafting on this project. Shawn set the goals, made the decisions
and is responsible for the result. This page records how that worked, including what went
wrong. It is updated at the end of every phase.

## Who did what

| Who | Role |
|---|---|
| Shawn | Requirements, scope, budget, design decisions and final approval |
| OpenCode, with a Qwen4-35B-A3B model running on Shawn's own hardware | First plan and local cluster tests |
| Claude Code with Claude Opus 5.6, from Anthropic | Review of the plan against the assignment, the rewritten plan, and the build |

## How the work is controlled

- **The plan comes first.** No application code was written until the plan had been reviewed.
- **An AI does not review its own work.** Claude Code reviewed the plan that the local model
  wrote. Now that Claude Code is the builder, Shawn does the reviews when they are needed, and may
  add a pass by the local model. Independent tools, real data and real runs do the rest.
- **Every phase ends with a check that can fail,** such as a test or a command with a known
  result. An AI saying that something works is not accepted as proof.
- **People approve anything that costs money or is hard to undo.** Agents may not create or
  destroy cloud resources, or push code, without approval.
- **Claims need evidence.** Estimates are labelled as estimates until they are measured.

## What the plan review caught

These problems were in the first AI-written plan and were fixed before any code existed.

| Problem | Why it mattered |
|---|---|
| Every `events-api` pod had its own database | Two pods could give different answers, and a restart would lose data |
| The working system would have been local clusters, with GKE only described | It did not meet the first item in the assignment |
| The design used ingress-nginx | It was retired in March 2026 and gets no security fixes |
| Log queries were written for a homemade table layout | They would not have worked on the logs that GKE exports |
| The cluster command used an option that the installed k3d version does not have | The first build phase would have failed |

## Where human judgement changed the result

- Shawn moved the build from the small local model to a stronger one after the plan review,
  because mistakes in the Terraform and cluster networking would be slow and costly to find.
- Shawn made it clear that the local cluster was only for testing, which made GCP the
  deliverable.
- Shawn corrected the reviewer's assumption that something had to be running in GCP during
  grading. That removed the hosting cost.
- Shawn asked for blue/green releases, which neither AI had proposed.
- Shawn asked whether access control was covered. The reviewed plan named four roles but did
  not say what each one could do, and it left `events-api` open to anyone.
- Shawn required every feature to be visible in the observability. A check then found that
  failover, releases, database health and refused requests were not.
- Shawn asked for services to test their connections when they start, with clear logs. On its
  first run, this showed that new pods are blocked for a moment while their network rules load.
- Shawn then asked whether the deployment had to wait for those rules. The applications already
  did, but the job that prepares the database did not. It had been refused three times and had
  passed on its last allowed attempt.
- Shawn tried the running service and noticed that it gave a price for a ticker that does not
  exist. Unknown tickers are now refused, and counting them became an operational metric.
- Shawn asked for the ticker list to become a regression test, with test transactions that only
  the CI/CD user can send. On its first release, the test found a fault in the AI's release
  script: the preview had been answered by an older version that was still in the slot.
- Shawn asked whether all the code followed the engineering rules. It did not. Input from callers
  was checked, but many internal functions trusted their parameters, and some rejections and
  fallbacks were silent. For example, an invalid price from `quotes-api` would have been stored.
- Shawn set the service targets at 99.95% and 100 ms, which are stricter than the AI's proposal of
  99.9% and 300 ms. The plan now says openly which parts of the design may not reach them.
- Shawn reviewed the Terraform and found it light on comments. Half of the blocks did not say what
  they were for. Each one now says what it does and why, and often where to look when it fails.
- Claude proposed to have its own work reviewed by a new Claude session. Shawn pointed out that it
  would probably make the same errors and miss them, and dropped the rule.
- During the first cloud session, Shawn watched the Google Cloud console while Claude read the logs.
  When the public address did not work, Shawn asked Google's own assistant, Gemini, for a second opinion.
  It suggested the same restart as Claude, and that solved it.
- Shawn's screenshots showed gaps that Claude had missed: an alert that led to a runbook that did not
  exist, no alert for slow responses, and sample errors that had been sent three times.
- Claude had planned to cause an incident on purpose. Shawn decided that the real faults of the evening
  already told a better story, and left it out.
- Claude kept proposing more paid sessions, to test failover. Shawn pointed out, for the second time, that
  the assignment does not expect a live test. The documents now say what was designed and not tested.
- Shawn kept the extra practices as discussion topics, so that the design did not grow beyond
  what two small services need.

## Record for each phase

| Phase | What AI produced | What a person or a review had to correct |
|---|---|---|
| Planning | Both versions of the plan, and the draft documents | See the two sections above |
| 1. Local test cluster | The cluster configuration, the scripts and their checks | The build session's tests passed: two full rebuilds, and three deliberate faults that the scripts had to catch. A change meant to make startup faster made no measurable difference (54 seconds before and after). |
| 2. Applications | Both services, 87 tests, a regression test, automatic checks for GitHub, the Helm charts, and the release and rollback scripts | The tests found that the application's database account was not allowed to connect. The first deployment showed that phase 1 had missed a network fault: some connections failed, and network policies were not always enforced. The database job nearly failed a release because it did not wait for its network rules. The release script counted ready pods without checking their version, so it could have released an older version by mistake. All four were AI mistakes or gaps, and all are fixed and tested. |
| 3. Terraform foundation | The Terraform for access, images, log exports, service targets and the budget, with its own tests, and six queries | Creating it worked the first time. Checking the results found two AI mistakes. The queries counted some log lines twice, because BigQuery can receive a line more than once. One permission had been granted six times, so removing one log export would have stopped the other five. Both are fixed. The first query results also looked believable but were based on less than half of the log lines. Comparing them with the original files showed it. |
| 4. Terraform platform | The Terraform for the clusters, network, database, address and firewall, and the scripts that start and end a session. Nothing was created. | The checks found AI mistakes before they could cost money. A logging setting that the security scan recommends would have written the database password into the logs, because of how the schema job set it. The script that starts a session would have stopped after about 20 minutes, when it handed over to the next script. A change to the release script made it wait the full time limit before it refused a broken version, which would have been 15 paid minutes in Google Cloud. The first teardown script tried only once, and could have mistaken a missing answer from Google for "nothing is left". All are fixed and have tests. |
| 5. First cloud session | The session itself: creation, 45 minutes of traffic, the diagnosis of each fault, the teardown, and the [page about it](first-cloud-session.md) | The simulated tests had passed, but the first real run found five faults in the AI's scripts. The worst two: the release script caused 120 errors with its own test requests, which used up the error budget, and two of its release steps passed although the new version had not answered a single request. Claude also first doubled the pods of the wrong application when it looked for the cause of slow responses. All five are fixed. The slow responses are not fully explained. |
| 6. Dashboard and documents | The Grafana dashboard, the coverage page and the leadership summary | Shawn pointed out that a reviewer may only check the listed deliverables. The README now starts with those. Claude proposed a rollout over 90 days, which is a common template. Shawn pointed out that the platform had gone from nothing to live tests in a few hours, so it is now about four weeks. Shawn also took the pictures in Grafana and Cloud Trace. |

## What we learned

- **AI wrote quickly, and tests found what was wrong.** Most of the mistakes on this page did not look like
  mistakes. They looked like working code, passing checks or believable numbers.
- **A check that passes can still prove nothing.** Two release steps passed although the new version had
  answered no requests. Each check now has to show that it tested the right thing.
- **Simulated tests are not enough.** Five faults appeared only in the first real session, although every
  simulated test had passed.
- **The best corrections were short questions from a person:** does this ticker exist, does all the code
  follow the rules, and does the assignment even ask for this?
- **AI tends to do more than was asked.** It kept suggesting more tests, sessions and features. Somebody has
  to decide what is enough.

**What a team should have in place first:** written rules for the code, tests that can fail, a spending limit,
approval by a person before anything is created or deleted, and somebody who can explain every part.

We did not measure how much time AI saved, so we make no claim about it.
