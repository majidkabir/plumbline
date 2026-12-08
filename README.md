# plumbline

A Claude Code plugin with two tracks:

- **Task track** (`/plumbline:task`): give it one task with acceptance
  criteria for a Spring Boot service, get a pull request back. No person in
  the loop until the PR.
- **Requirements track** (`/plumbline:req-*`): takes a new piece of software
  from raw requirements to reviewed deliverables, one human-approved step at a
  time. Frozen: kept working, not extended. Use the task track.

## Task track

For teams where nobody has time, or the depth, to review a plan or every line
of AI-written code. Instead of asking people to judge, the run proves what it
can with checks that fail the build, and points a senior at what it cannot.

> **Status: experimental.** The script's control flow is tested end to end
> with a fake Claude and a fake build (`sh tests/run.sh`, on Linux and macOS
> in CI). It has **not yet been run with a real model on a real Spring Boot
> repository**, and the Java templates have not been compiled in CI. Pilot it
> on a non-critical service first, and have a senior read every PR until
> `task.sh stats` gives you reason not to.

```
task.md (your acceptance criteria)
  writer:   plan + failing tests     -> test reviewer (fresh)    -> tests frozen
  writer:   code                     -> build, ArchUnit, SpotBugs, mutation score
  reviewer: code + security (fresh)  -> findings count only with a failing proof test
  script:   risk score               -> pull request             -> metrics
```

One writer session does every edit, so plan, tests and code come from one
context. Reviewers start fresh. `task.sh run` drives the steps with
`claude -p` and JSON-schema output, so no prompt has to remember the order of
steps or a file format.

### Quickstart

Once per repository, by a senior:

1. Install `jq`, Docker, Claude Code 2.1.259 or later, and `gh` (GitHub) or
   `az` with `az extension add --name azure-devops` and `az login` (Azure
   DevOps).
2. In Claude Code, in the repository: `/plugin marketplace add majidkabir/plumbline`,
   `/plugin install plumbline@plumbline`, then `/plumbline:task-init`.
3. Review and merge the PR it opens. It holds the rules every run is held to:
   build commands, spending limits, `branch_prefix`, and the paths that
   always need a senior.

Per task, by any developer (the plugin installs itself from
`.claude/settings.json` when you open the repository):

1. Copy `docs/tasks/TEMPLATE.md` to `docs/tasks/<ID>/task.md` and write the
   acceptance criteria, or have a Jira MCP server connected.
2. Run `/plumbline:task <ID>` (a task id, a Jira key or a Jira link).
3. Wait. A run takes from minutes to an hour and is limited to
   `max_run_cost_usd` (25 by default). You get a pull request.

| Command | What it does |
|---|---|
| `/plumbline:task-init` | Once per repo: task policy, ArchUnit rules, SpotBugs, pitest, Testcontainers, migration rollback test, API contract test. Opens a PR a senior merges. |
| `/plumbline:task <ID>` | Builds `docs/tasks/<ID>/task.md`, or the Jira issue `<ID>`, into a pull request. |

**From Jira.** With a Jira MCP server connected, the run saves the issue as
`docs/tasks/<ID>/jira.md` (without people's names) and copies its acceptance
criteria word for word into `task.md`. If the issue has none, the run drafts
them; if a comment changed one, the comment's version is used. Both cases
are flagged for a senior. When the PR is open, the issue gets a comment with
the link and the risk, and moves to `jira_transition` from the policy if you
set one.

### What you get back

- **A ready PR labelled `plumbline: low risk`.** No policy rule fired.
- **A ready PR labelled `plumbline: needs senior review`.** The PR lists the
  exact reasons: migrations, security or build files, API changes, size,
  files outside the plan, weak tests, review findings no test could prove,
  and choices the run made where the task was unclear ("decided without the
  task owner"). A senior checks those points, not the whole diff.
- **A draft PR.** The code review proved problems that are still open after
  the allowed rounds; their failing proof tests are in the branch.
- **A draft PR labelled `plumbline: blocked`.** The run could not reach a
  correct change. It says why, at which step, and what to do. Fix that and
  run the same command again: it continues from that step.

To change a PR, push to its branch like any other. To start over, delete the
branch and run the task again. Logs and every agent step's output stay on the
machine that ran it, in `.git/plumbline/run/<ID>/`.

### What the script enforces, not the model

- **Every acceptance criterion has a test**, named `acN_...`, that fails
  before the code exists and passes after. A test that passes too early is
  rejected, and so is one that cannot start (Spring context, Docker): that is
  broken, not failing.
- **Tests are frozen** once reviewed: the code must pass them unchanged.
  Existing tests the task has to change are changed, and reviewed, before the
  freeze. A test the writer believes is wrong goes to the test reviewer as a
  dispute; disputes are counted and limited.
- **Full build** with every existing test, ArchUnit rules and SpotBugs with
  FindSecBugs (existing findings baselined, so only new code is held to it).
- **Review findings need proof.** A code reviewer's blocker or major finding
  becomes work only with a new `*ProofTest`: a `@SpringBootTest` through the
  real API, on Testcontainers, no mocks. If the test fails, it is frozen and
  the fix must make it pass. If it passes, the finding is dropped. A finding
  without a working proof changes nothing but is listed on the PR and flags
  it for a senior. One full review, then one that checks only the fix. No
  follow-up tasks are created.
- **Reviewers do not change code.** The test reviewer has read-only tools;
  anything the code reviewer leaves behind besides proof tests is undone.
- **Mutation score** (pitest: how many deliberately planted bugs the tests
  catch) on the changed classes; survivors are listed on the PR.
- **Migrations**: `LiquibaseRollbackTest` (added by task-init) applies, rolls
  back and reapplies every changeset on a real Postgres in the build. Drops,
  renames, type changes and NOT NULL without a default are flagged, in SQL and
  Liquibase YAML/XML alike, and so are edits to existing changelogs. Applied
  Flyway migrations are never edited.
- **API contract**: breaking OpenAPI changes are flagged (openapi-diff).
- **Limits**: claude steps, cost and time per run, review rounds, retries.
- **Policy from the default branch**: a run cannot loosen its own rules. The
  run's state lives under `.git/`, outside the files the agent edits.
- **Optional**: `security_review = yes` also runs Claude Code's built-in
  `/security-review`; its output goes on the PR as a note.

It never stops to ask. An unclear point gets the safest reading, and the PR
lists it. Merging stays with your reviewers.

### What it does not protect against

- **It is not a sandbox.** The agent may run the build, and a build runs
  whatever the build file says, with the environment of whoever started the
  run. Run tasks in a dev container or on a CI runner that holds only the
  credentials the build needs. A hook blocks edits a step should not make,
  but it is a guard against mistakes, not a security boundary.
- **Source code and Jira text go to your Claude provider**, under whatever
  agreement your Claude Code setup has.
- **A risk label is rules, not judgement.** "Low risk" means no rule fired.
- **Known gaps:** the Java templates need adapting to your Spring Boot and
  Testcontainers versions (task-init does this and must get a green build);
  `LiquibaseRollbackTest` checks every changeset, so a history without
  rollbacks needs them added or the test narrowed; multi-module and Gradle
  builds are less tested than single-module Maven.

**Is it paying off?** Every run writes `docs/tasks/<ID>/metrics.tsv`: minutes,
cost, claude steps, review rounds, disputes, risk, and whether it ended ready,
draft or blocked. `task.sh stats` lists all runs and how many commits people
added to each PR branch after the run. It does not know review time or later
defects: track those yourself during a pilot.

## Requirements track

Every command does one step, writes one deliverable, opens it as a pull
request and stops. Merging the PR is the approval. The next command refuses to
run until the previous deliverable is merged.

**Status:** Stage 1 (requirements analysis) works. Stages 2 to 7 are designed
in [docs/workflow.md](docs/workflow.md) and not built yet; stage 8, the build
loop, is the task track above.

## Install

In the project you want to build:

```
/plugin marketplace add majidkabir/plumbline
/plugin install plumbline@plumbline
/plumbline:task-init     # task track
/plumbline:init          # requirements track
```

Both add the marketplace to `.claude/settings.json`, so the rest of the team
gets the plugin when they open the project.

You need git and a POSIX shell (Git Bash on Windows; untested there so far),
plus `jq` and Docker for the task track. For automatic pull
requests: the GitHub CLI `gh` when origin is on github.com, or the Azure CLI
`az` with the `azure-devops` extension when it is on Azure DevOps
(`dev.azure.com` or `*.visualstudio.com`). Without one, the branch is pushed and
you open the PR by hand. Without a remote it works in local mode: merging the
step's branch into `main` is the approval.

**Branch names.** Branches are named `plumbline/<step>-<time>` and
`plumbline/task-<ID>`. If your repo requires another prefix, set
`branch_prefix = feature/` in `docs/standards/task-policy.conf` (task track,
shared by the team) or run `git config plumbline.branchPrefix feature/`
(both tracks, per clone).

**Files your tooling keeps changed.** If a hook or team kit keeps files
modified or untracked in the working tree (`.claude/`, `.mcp.json`,
`CLAUDE.md`), you don't need to stash them. `begin` records them, leaves them
alone and never commits them. Only a file that changes after `begin` counts
against the step.

**Tests:** `sh tests/run.sh`.

## Stage 1: requirements

| Command | Deliverable | You review |
|---|---|---|
| `/plumbline:init` | `docs/standards/`, filled from the repo (build files, config, deployment, CI, docs, code), each value citing its file | Stack, constraints and company rules |
| `/plumbline:req-register` | `docs/req/register.md` | Nothing dropped, nothing sharpened |
| `/plumbline:req-quality` | `docs/req/quality-report.md` | Scores and gaps |
| `/plumbline:req-clarify` | `docs/req/questions.md`, `assumptions.md` | You answer and decide |
| `/plumbline:req-resolve` | all four, updated | Your answers applied, new scores |
| `/plumbline:req-baseline` | `docs/req/baseline.md` | Sign-off |
| `/plumbline:status` | | Where you are and what is next |

`req-clarify` and `req-resolve` repeat until no requirement is blocked.

Put the raw requirements in `docs/req/input/` as `.md` or `.txt` before
`req-register`.

## What keeps it honest

These are enforced by a script, not by asking a model to behave:

- **Gates.** A step runs only when its inputs are merged into the default
  branch. A hook blocks the command before it starts.
- **Verbatim sources.** Every stated requirement quotes its source, and the
  quote must exist word for word in the named input file.
- **Write scope.** A step can only change its own files. Anything else fails
  the step.
- **Complete scoring.** Every requirement is scored on six checks, and every
  score below 2 must be covered by a question, an assumption or a deferred item.
- **Staleness.** The quality report records which version of the register it
  scored. Change the register and the report must be redone before you continue.
- **No silent decisions.** The baseline cannot be signed off while a
  requirement scores 0, a blocker question is open or an assumption is pending.

Separate agents do the writing and the judging. The agent that writes the
register does not score it, and a reviewer that sees only the register reports
what a developer would have to guess.

## Company standards

`init` copies defaults into `docs/standards/`. They are yours to edit:

- `stack.md`: stack and architecture constraints. Feasibility is judged against it.
- `requirements-rules.md`: statement rules, vague words, what each score means.
- `gap-checklist.md`: areas requirement documents tend to leave out.
- `nfr-baselines.md`: default targets, proposed as assumptions when sources are silent.

To change the defaults for every new project, fork this repo, edit
`plugins/plumbline/templates/standards/` and point
`templates/settings-snippet.json` at your fork.

## Layout

```
.claude-plugin/marketplace.json
plugins/plumbline/
  skills/      one per command
  agents/      requirements: analyst, critic, feasibility checker, fresh eyes, clarifier, acceptance writer
               tasks: task intake (Jira), standards surveyor
  prompts/     task run: writer, test reviewer, code reviewer (used by task.sh run)
  schemas/     JSON schemas for the writer's and reviewers' answers
  hooks/       gate hook
  scripts/     plumbline.sh and lint.awk (requirements), task.sh, task-lint.awk and guard-hook.sh (tasks), lib.sh (shared)
  templates/   default standards, task policy, Spring Boot setup files, PR review checklists
```
