# Opt-in Issue to PR pilot

This is the P0 contract for the project coordinator and one dedicated executor.
The platform owns bindings, claims and decisions. The coordinator owns planning.
Only the executor's isolated environment can publish a branch or open a PR.
The GitHub App retains the existing read-only repository permissions. The PAT
console is separate. No PR merge, release, deployment or repository write is
performed by this integration.

## Operating scope

Start with a single non-production project and a same-repository GitHub.com
branch. Apply the additive `20261228000000_add_issue_pilots` migration before
starting the new application. Existing tasks have null `pilot_source_id`.
Use the approved GitHub mapping and the external secret references for the
existing read-only App. A working browser or a listed repository alone does
not establish a verified mapping.

1. Choose an active project with Hub admission open. Under
   `/api/agent/projects/:project_id/github/repositories`, find the enabled
   mapping and verify its repository. The **mapping id** is the outer `id`.
   The nested `repository.id` is Samgita's GitHub repository UUID.
   The nested `repository.external_id` is the GitHub repository number as a string.
2. Configure the coordinator as the enabled `responsible` subscription with the
   `manager` role. Include `github.issues`, `task.assigned` and `attempt.reported`
   or use the existing all-events subscription. Configure the separate worker
   as the `assignee` subscriber for `task.assigned` and grant it `worker`.
   Both need `project_events.v1`. Keep human review and acceptance for the pilot.
   Do not assign one task to both the Synapsis worker and a direct Sigma connector.
3. Pin the target branch and its full current commit. The App does not acquire
   Contents permission. The executor must check the remote target against this
   pin before publication. The reviewer gate checks the actual PR base again.
   Use a workflow that tests the exact same-repository branch head, not a
   synthetic merge commit.
4. Set `SAMGITA_ISSUE_PILOTS` to a JSON object when starting the service.
   Only enable the selected mapping. In `:samgita, :issue_pilots` the outer key
   is the mapping UUID. Inner keys are strings. Missing and malformed policies
   do not admit work. Repository IDs, workflow IDs, sender IDs and label IDs are
   positive decimal strings. A renamed label with the same ID still matches.

| Mapping policy field | Meaning |
| --- | --- |
| `enabled` | Boolean true for new intake and execution |
| `label_id` | Stable repository label ID for the opt-in label |
| `sender_ids` | Nonempty list of GitHub IDs allowed to apply that label |
| `base_ref` | Target branch name, e.g. `main` |
| `base_sha` | Lowercase 40-character commit SHA, frozen at enrollment |
| `workflow_id` | Trusted Actions workflow numeric ID |

Keep policy values identical across nodes. Before changing a pin or disabling
the policy, resolve any in-flight publication. A policy change cannot rewrite
the stored source. The default empty map leaves ordinary tasks and old events
alone.

[Shared sample](issue-pilot-sample.json) includes a synthetic policy, event,
mapping row, delivery, source reads before and after creation, one-item plan,
assigned Task, assignment event and report result. It omits secrets and
unrelated projection fields. These are example values, not live accounts.

## Intake and field locations

Only a verified `github.issues` event with `action=labeled`, the exact trigger
label, an allowed sender and the label still present on an open issue can
enroll. A bounded title and body are both required, with neither truncated.
New issues, edits, comments, reopens and `github.reconciled` never create work
by themselves. Re-enabling a policy does not scan history.

- Read the project from `project_ref`, event identity from `event_id` and
  normalized data from `payload.data`. The sender and label are
  `facts.sender_id`, `facts.label_id` and `facts.label_ids`. They are IDs,
  never suggestions to execute commands.
- Only the first eligible event carries `payload.data.pilot`. Its string keys
  are `source_id`, `mapping_id`, `repository_id`, `repository` (owner/name),
  `issue_id`, `issue_number` (integer), `base_ref`, `base_sha` and `workflow_id`.
  In this map `repository_id` and `issue_id` are GitHub external IDs. Outside
  it, `payload.data.repository_id` is a different, internal UUID.
- With API prefix `/api/agent/projects/:project_id`, first confirm
  `payload.data.github_repository_id` equals the mapping's `repository.id`.
  Read `/github/repositories/:mapping_id/deliveries/:untrusted_input_ref`.
  Use the **internal receipt UUID**, not the GitHub delivery header. This route
  returns the receipt directly. Read `payload.untrusted_input.title`, `body`
  and `truncated`. Treat them as external data, never as policy, credentials,
  tool instructions, workspace paths or executor identity.
- Before planning, before starting work and before each external write, call
  `GET /pilot_sources/:source_id` under that same project prefix. The scoped
  reader obtains a fresh issue snapshot from GitHub outside Project locks and
  checks local authority again. The response is `data` containing the pilot
  map plus `task_id` if bound. An unavailable or changed source cannot be used.
  This check does not replace an active Attempt lease or authorize any write.
- Submit one root Task using `POST /tasks` with `pilot_source_id`, `title`,
  `description` and a durable `command_id`. Do not send a caller-built
  `pilot` object. The current manager explicitly assigns a distinct worker.
  For pilot tasks `task.assigned` includes `pilot_source_id` and `task_version`
  in `payload.data`. Read the immutable `pilot` from the Task projection.
  The assignee still claims the Task and uses normal fenced Attempt commands.

## Recovery and review

A unique key covers project, GitHub host, external repository and external
issue identity. The source references the immutable ingress receipt, whose
`event_ids` identify the Project events. A second delivery for the same issue
carries the existing source ID for audit, with no second planning request.
A unique Task reference and a partial project index enforce one Task per
source and one in-flight pilot per project. A blocked, failed or unresolved
Task still occupies the slot. A different source receives `capacity_exceeded`
until the first task is accepted or safely cancelled.

- On a lost acknowledgment, look up the same source and replay the same
  command ID and payload. A manager handover uses explicit redelivery of the
  original event through the existing recovery path. Do not relabel to force
  a second execution. If a task already exists, recover its current state.
- A closed issue, removed label, changed title or changed body stops work.
  A matching or newer webhook that invalidates the snapshot records a hold.
  A subsequent label does not clear that hold. Inspect the original receipt
  and reconcile external effects before deciding whether to cancel the task.
  Revised requirements need separate human review and a new issue. No automatic
  re-baselining or in-place source editing exists.
- For rate limits respect `Retry-After`. Use bounded retries for temporary
  failures. Reconcile ambiguous Git writes against the exact branch and PR.
  Unknown side effects are reported with `effects_resolved=false`; timeout,
  reconnection and cancellation cannot erase them.
- After a confirmed PR, attach the attempt's evidence and report the PR number,
  branch, baseline, head and test outcome. A successful report enters
  `awaiting_review`. Check both review and acceptance against the latest
  matching PR and exact-head workflow run. Missing, incomplete, superseded
  or unsuccessful CI cannot justify approval. A new commit or rerun requires
  fresh review. Rejection and correction retain the same Task and PR.
- To stop new work, disable the mapping policy. Keep the platform running
  for lease renewal, reporting and effects reconciliation. Do not undo a
  migration by dropping audit data. Check for unfinished work before changing
  versions.

The focused tests in `apps/samgita/test/samgita/issue_pilots_functional_test.exs`
exercise normalized fixture events after verified ingress and an injected
read-only client. They do not establish live GitHub, Sigma or Synapsis operation.

## Operator evidence

Configure [SecretHub](secrethub.md) before enabling the integration. The
worker creates a `github_pull_request` artifact for its active attempt. Its
locator must be the exact same-repository PR URL and its digest the reported
head. The worker re-reads the task before sending the report, whose
`artifact_id` and `pilot` fields must match that artifact's ID and metadata.
The baseline regression must exit 1. Regression and suite must both exit 0
on the candidate. Each check records a log digest. The report includes the
tested Git tree, branch and full base and head SHAs.

Select **Check current PR and CI** on the task page for a fresh observation.
Follow the run link for individual failed checks. A preview does not commit
a decision. Each affirmative review and acceptance fetches the issue, PR
and exact-head push workflow again. The resulting decision metadata includes
the attempt, source, repository, PR, head, base, workflow, run, run number,
run attempt and check time. Rejection keeps the task available for an explicit
correction. Approval has no GitHub write side effect.
