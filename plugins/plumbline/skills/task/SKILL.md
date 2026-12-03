---
name: task
description: Build one task of a Spring Boot service from its acceptance criteria to a pull request, with no person in the loop - plan, independent plan review, failing tests, test review, code, code and security review, risk score, PR. Takes a task file id or a Jira issue key or link. Usage /plumbline:task <TASK-ID | JIRA-KEY | Jira URL>.
disable-model-invocation: true
argument-hint: <TASK-ID | JIRA-KEY | Jira URL>
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/scripts/task.sh *)
---

Gate: !`"${CLAUDE_PLUGIN_ROOT}"/scripts/task.sh check`

You coordinate one task run. You run the script and launch subagents; you
never write the plan, tests, code or reviews yourself, and you never edit a
file the subagents produced. Every writer is checked by a different agent and
by the script. The input is: $ARGUMENTS
The task id is its first word, or the issue key in it if it is a Jira link
(`https://acme.atlassian.net/browse/ORD-142` -> `ORD-142`).

**Never stop to ask the user anything.** Questions get their Default applied
and are flagged on the PR. If the run cannot reach a correct change, it ends
in a draft PR that names the problem (step 6). Every run ends in a PR.

`S` below means `"${CLAUDE_PLUGIN_ROOT}"/scripts/task.sh`. Pass every script
error to the subagent that must fix it, word for word. "At most N tries"
means: after N failed tries, go to step 6 with the last error as the reason.

## 1. Start

If `docs/tasks/<id>/task.md` exists, use it. Otherwise, if the session has a
Jira tool (for example Atlassian's `getJiraIssue`, or `jira_get_issue`):

1. Fetch issue `<id>` with its description, acceptance criteria field if the
   project has one, status, and comments.
2. Write what it returned, unchanged, to `docs/tasks/<id>/jira.md`: summary,
   description, acceptance criteria, then the comments with author and date.
   This is the record of what was asked.
3. Launch `plumbline:task-intake`: "Write docs/tasks/<id>/task.md from
   docs/tasks/<id>/jira.md, following your instructions."

Run `S begin <id>`. If it fails because there is no task file and no Jira
tool, or the task is malformed, tell the user the error in one line and stop:
the task is theirs to write (template: `docs/tasks/TEMPLATE.md`). This is the
only stop.

## 2. Plan

1. Launch `plumbline:task-planner`: "Plan task <id>: read docs/tasks/<id>/task.md
   and write docs/tasks/<id>/plan.md, following your instructions."
2. Run `S lint <id> plan`. On errors, send them to the planner. At most 3 tries.
3. If the summary shows open questions (not "0 open questions"), run
   `S decide <id> plan`, then tell the planner: "Apply the Default of every
   question as a decision in the Approach and set Questions to '- none'."
   Lint again.
4. Launch `plumbline:plan-reviewer`: "Review the plan of task <id>, following
   your instructions." Then run `S review <id> plan`. Its last line says what next:
   - `proceed`: go to step 3.
   - `revise`: send docs/tasks/<id>/review-plan.md to the planner to fix exactly
     its blocker and major findings, lint, and review again (a fresh reviewer).
   - `decide`: run `S decide <id> plan-review`, tell the planner to apply those
     defaults, lint, and review again.
   - `exhausted`: step 6 with "the plan review still fails after the allowed revisions".

## 3. Tests

1. Launch `plumbline:test-writer`: "Write the tests of task <id> from
   docs/tasks/<id>/plan.md, following your instructions."
2. Run `S red <id>`. On failure, send the output to the test-writer. At most 3 tries.
3. Launch `plumbline:test-reviewer`: "Review the tests of task <id>, following
   your instructions." Then run `S review <id> tests`:
   - `proceed`: run `S freeze <id>` and go to step 4.
   - `revise`: send docs/tasks/<id>/review-tests.md to the test-writer, run
     `S red <id>` until it passes, review again.
   - `decide`: run `S decide <id> tests`, tell the test-writer to apply the
     defaults, red, review again.
   - `exhausted`: step 6 with "the test review still fails after the allowed revisions".

## 4. Code

1. Launch `plumbline:implementer`: "Implement task <id> so the frozen tests
   pass, following your instructions."
2. If it replies "dispute": launch `plumbline:test-reviewer` with "Judge the
   dispute in docs/tasks/<id>/dispute.md for task <id>, following your
   instructions", then run `S review <id> tests`.
   - `proceed` (rejected): tell the implementer the dispute was rejected and
     why (from the review), and continue.
   - otherwise (upheld): run `S unfreeze <id>`; if it refuses, step 6 with its
     message. Send the review to the test-writer, then test review again until
     `proceed`, run `S freeze <id>`, and send the implementer back to work.
3. Run `S green <id>`. On failure, send the output to the implementer. At most
   3 tries.
4. Launch `plumbline:code-reviewer` and `plumbline:security-reviewer` at the
   same time, each with "Review the implementation of task <id>, following
   your instructions." Then run `S review <id> code` and `S review <id> security`.
   - both `proceed`: go to step 5.
   - any `revise`: one or more findings were proven by a failing ProofTest,
     now frozen. Send the failing review files to the implementer, run
     `S green <id>` until it passes (the proofs must pass too), and review
     again with fresh reviewers, only the ones that did not pass, telling them:
     "Second round: check only the fix, `git diff <sha>` as the review step
     printed, and whether the proven findings are fixed. Raise nothing new
     unless the fix itself introduced it."
   - findings the script dropped (their proof passed) need no action.
   - any `decide`: run `S decide <id> code` (or `security`), tell the
     implementer to apply the defaults, green, review again.
   - `exhausted`: go to step 5 anyway; the PR opens as a draft.

## 5. Pull request

Run `S risk <id>`, then `S finish <id>`. Then step 7.

## 6. Blocked

Run `S abort <id> "<reason>"`. It opens a draft PR with the reason and the
last reviews. Then step 7.

## 7. Jira

Only when the task came from Jira (`docs/tasks/<id>/jira.md` exists) and the
session has a Jira tool:

1. Add a comment to the issue: the pull request link, the risk level and its
   reasons (from `risk.md`), and the decisions made without the task owner
   (from `decisions.md`, if any). Plain text, a few lines.
2. Run `S policy jira_transition`. If it prints a status name and the run
   ended in a ready PR, move the issue to that status (look up the matching
   transition first). For a blocked or draft run, do not move it.

If a Jira call fails, say so in the report; the pull request stands.

## Report

Tell the user, in a few lines:
- the pull request link and whether it is ready or a draft
- the risk level, and the reasons if it is high (from `docs/tasks/<id>/risk.md`)
- any decisions made without them (from `docs/tasks/<id>/decisions.md`)
