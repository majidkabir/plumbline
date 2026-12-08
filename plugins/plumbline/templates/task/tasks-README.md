# Tasks

One folder per task: `docs/tasks/<TASK-ID>/task.md`. Copy `TEMPLATE.md`, fill it
in, then run `/plumbline:task <TASK-ID>` in Claude Code.

Your part is the acceptance criteria. Write each one as
`- AC-n: Given ..., when ..., then ...` with real values: numbers, error codes,
what is saved and what is not. Every criterion becomes a test that must fail
before the code is written and pass after, so a vague criterion becomes a vague
test.

The run never stops to ask. When a criterion can be read two ways, it picks
the safer reading and lists that choice on the pull request for you to check.

The other files in a task folder are written by the run: the plan, the reviews,
the checks and the risk report. They are part of the pull request.

If a run ends "blocked", its draft PR says why and what to do. Fix that and
run the same command again: it continues from where it stopped.
