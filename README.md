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

```
task.md (your acceptance criteria)
  writer:   plan + failing tests     -> test reviewer (fresh)    -> tests frozen
  writer:   code                     -> build, ArchUnit, SpotBugs, mutation score
  reviewer: code + security (fresh)  -> findings count only with a failing proof test
  script:   risk score               -> pull request             -> metrics
```

One writer session does every edit, so plan, tests and code come from one
context. Reviewers start fresh and only read. `task.sh run` drives the steps
with `claude -p` and JSON-schema output, so no prompt has to remember the
order of steps or a file format. A task run takes from minutes to an hour; it
can be resumed with the same command.

| Command | What it does |
|---|---|
| `/plumbline:task-init` | Once per repo: task policy, ArchUnit rules, pitest, Testcontainers, API contract test. Opens a PR a senior merges. |
| `/plumbline:task <ID>` | Builds `docs/tasks/<ID>/task.md` into a pull request. |
| `/plumbline:task <JIRA-KEY>` | Same, starting from a Jira issue (key or link) when a Jira MCP server is connected. |

**From Jira.** With a Jira MCP server connected (Atlassian's remote server or
any other), `/plumbline:task ORD-142` fetches the issue, saves it as
`docs/tasks/ORD-142/jira.md`, and copies its acceptance criteria word for word
into `task.md`. If the issue has none, the run drafts them and the PR says so
(senior review). When the PR is open, the issue gets a comment with the link
and the risk, and moves to `jira_transition` from the policy if you set one.

What the script enforces, not the model:

- **Every acceptance criterion has a test**, named `acN_...`, that fails
  before the code exists and passes after. A test that passes too early is
  rejected: it tests nothing new.
- **Tests are frozen** once reviewed. A hook blocks the writer from editing
  them (or the standards, task and plan) while it codes, and the script checks
  again afterwards. A test the writer believes is wrong goes to the test
  reviewer as a dispute, once.
- **Full build** with every existing test, ArchUnit rules and SpotBugs with
  FindSecBugs (existing findings baselined, so only new code is held to it).
- **Review findings need proof.** A code reviewer's blocker or major finding
  (security included) only counts with a new `*ProofTest`: a `@SpringBootTest`
  through the real API, on Testcontainers, no mocks. The script runs it: if it
  passes, the finding is dropped; if it fails, the test is frozen and the fix
  must make it pass. Without a proof, the finding becomes a note on the PR.
  One full review, then one that checks only the fix. No follow-up tasks are
  created; only security, data-loss and breaking-change concerns a test cannot
  settle go to a senior.
- **Mutation score** (pitest) on the changed classes; surviving mutants are
  listed on the PR.
- **Migrations**: `LiquibaseRollbackTest` (added by task-init) applies, rolls
  back and reapplies every changeset on a real Postgres in the build. Drops,
  renames, type changes and NOT NULL without a default are flagged, in SQL and
  Liquibase YAML/XML alike, and so are edits to existing changelogs. Applied
  Flyway migrations are never edited.
- **API contract**: breaking OpenAPI changes are flagged (openapi-diff).
- **Optional**: `security_review = yes` in the policy also runs Claude Code's
  built-in `/security-review`; its output goes on the PR as a note.
- **Policy from the default branch**: a run cannot loosen its own rules.

It never stops to ask. An unclear point gets the safest default, and the PR
lists it under "decided without the task owner". The PR is labelled
`plumbline: low risk` or `plumbline: needs senior review` with the exact
files and reasons (migrations, security, API, build files, size, files outside
the plan, weak tests, reviewer notes). A run that cannot reach a correct change
opens a draft PR labelled `plumbline: blocked` that says why. Merging stays
with your reviewers.

Setup: `/plumbline:task-init`, review and merge its PR, then copy
`docs/tasks/TEMPLATE.md` to `docs/tasks/<ID>/task.md`, write the acceptance
criteria and run `/plumbline:task <ID>` (or `task.sh run <ID>` in a
terminal). Needs `jq`, Claude Code 2.1.259 or later, and Docker for
integration tests. On subscription plans, `claude -p` usage draws from the
Agent SDK credit.

**Is it paying off?** Every run writes `docs/tasks/<ID>/metrics.tsv`: minutes,
cost, writer steps, review rounds, disputes, risk, and whether it ended ready,
draft or blocked. `task.sh stats` lists all runs and how many commits people
added to each PR branch after the run. Judge it on that, after 5 real tasks.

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

You need git and a POSIX shell (Git Bash on Windows). For automatic pull
requests: the GitHub CLI `gh` when origin is on github.com, or the Azure CLI
`az` with the `azure-devops` extension when it is on Azure DevOps
(`dev.azure.com` or `*.visualstudio.com`). Without one, the branch is pushed and
you open the PR by hand. Without a remote it works in local mode: merging the
step's branch into `main` is the approval.

**Branch names.** Branches are named `plumbline/<step>-<time>` and
`plumbline/task-<ID>`. If your repo requires another prefix, set it once:
`git config plumbline.branchPrefix feature/`.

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
