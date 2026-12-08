---
name: task
description: Build one task of a Spring Boot service from its acceptance criteria to a pull request, with no person in the loop - one writer plans, tests and codes, fresh reviewers check the tests and the code, a script enforces the rest. Takes a task file id or a Jira issue key or link. Usage /plumbline:task <TASK-ID | JIRA-KEY | Jira URL>.
disable-model-invocation: true
argument-hint: <TASK-ID | JIRA-KEY | Jira URL>
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/scripts/task.sh *)
---

Gate: !`"${CLAUDE_PLUGIN_ROOT}"/scripts/task.sh check`

The run itself is a script: `task.sh run` calls Claude Code headless for each
step and decides everything else. Your part is only to get the task file in
place, start the run and report. Never stop to ask the user anything.

The input is: $ARGUMENTS
The task id is its first word, or the issue key in it if it is a Jira link
(`https://acme.atlassian.net/browse/ORD-142` -> `ORD-142`).

## 1. Task file

If `docs/tasks/<id>/task.md` exists, use it. Otherwise, if the session has a
Jira tool (for example Atlassian's `getJiraIssue`, or `jira_get_issue`):

1. Fetch issue `<id>` with its description, acceptance criteria field if the
   project has one, status, and comments.
2. Write what it returned to `docs/tasks/<id>/jira.md`: summary, description,
   acceptance criteria, then the comments with their dates. Leave out
   people's names and email addresses (write "reporter" or "commenter"): this
   file is committed.
3. Launch `plumbline:task-intake`: "Write docs/tasks/<id>/task.md from
   docs/tasks/<id>/jira.md, following your instructions."

With no task file and no Jira tool, tell the user in one line to write
`docs/tasks/<id>/task.md` from `docs/tasks/TEMPLATE.md`, and stop.

## 2. Run

Run `"${CLAUDE_PLUGIN_ROOT}"/scripts/task.sh run <id>` **in the background**
(it takes from minutes to an hour) and wait for it to finish. Do not do any
of its steps yourself. If it stops before its first step (a missing tool,
Docker not running), show the message: nothing was spent. If it stops later
as "blocked", it has already opened a draft PR that says why and what to do
next; do not try to repair the run.

## 3. Jira

Only when the task came from Jira and the session has a Jira tool: add a
comment to the issue with the pull request link, the risk level and its
reasons (from `docs/tasks/<id>/risk.md`), and the decisions made without the
task owner (from `docs/tasks/<id>/decisions.md`, if any). If
`task.sh policy jira_transition` prints a status and the PR is ready (not a
draft), move the issue to that status.

## Report

In a few lines: the pull request link and whether it is ready, a draft or
blocked; the risk and its reasons; decisions made without the user; time and
cost from `docs/tasks/<id>/metrics.tsv`. For a blocked run, add the "What
now" line from `docs/tasks/<id>/risk.md`.
