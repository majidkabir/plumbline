---
name: task
description: Build one task of a Spring Boot service from its acceptance criteria to a pull request, with no person in the loop - plan, independent plan review, failing tests, test review, code, code and security review, risk score, PR. Usage /plumbline:task <TASK-ID>.
disable-model-invocation: true
argument-hint: <TASK-ID>
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/scripts/task.sh *)
---

Gate: !`"${CLAUDE_PLUGIN_ROOT}"/scripts/task.sh check`

You coordinate one task run. You run the script and launch subagents; you
never write the plan, tests, code or reviews yourself, and you never edit a
file the subagents produced. Every writer is checked by a different agent and
by the script. The task id is the first word of: $ARGUMENTS

**Never stop to ask the user anything.** Questions get their Default applied
and are flagged on the PR. If the run cannot reach a correct change, it ends
in a draft PR that names the problem (step 6). Every run ends in a PR.

`S` below means `"${CLAUDE_PLUGIN_ROOT}"/scripts/task.sh`. Pass every script
error to the subagent that must fix it, word for word. "At most N tries"
means: after N failed tries, go to step 6 with the last error as the reason.

## 1. Start

Run `S begin <id>`. If it fails because `docs/tasks/<id>/task.md` is missing or
malformed, tell the user the error in one line and stop: that file is theirs
to write (template: `docs/tasks/TEMPLATE.md`). This is the only stop.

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
   - any `revise`: send the failing review files to the implementer, run
     `S green <id>` until it passes, and review again with fresh reviewers
     (only the ones that did not pass).
   - any `decide`: run `S decide <id> code` (or `security`), tell the
     implementer to apply the defaults, green, review again.
   - `exhausted`: go to step 5 anyway; the PR opens as a draft.

## 5. Pull request

Run `S risk <id>`, then `S finish <id>`.

## 6. Blocked

Run `S abort <id> "<reason>"`. It opens a draft PR with the reason and the
last reviews.

## Report

Tell the user, in a few lines:
- the pull request link and whether it is ready or a draft
- the risk level, and the reasons if it is high (from `docs/tasks/<id>/risk.md`)
- any decisions made without them (from `docs/tasks/<id>/decisions.md`)
