### What to review
- [ ] `docs/standards/task-policy.conf`: the build commands run on this project, and the `human_path` list covers every area where you want a senior to look at the change (and nothing that would flag almost every PR).
- [ ] `mutation_min` and `max_changed_lines` fit this codebase.
- [ ] The architecture test describes rules the code already follows. The build in this PR must pass: a rule the existing code breaks would block every task.
- [ ] The pitest and ArchUnit versions are ones your build allows.

Once merged, a task run reads this policy from the default branch only. Later changes to it always get the senior-review label.
- [ ] `branch_prefix` matches your branch rules, and the spending limits (`max_run_cost_usd`, `max_claude_calls`) fit your budget.
- [ ] You accept where runs happen: a build command runs whatever the build file says, with the environment of whoever runs the task.
