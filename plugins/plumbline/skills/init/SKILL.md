---
name: init
description: Set up a project for the plumbline workflow - company standards filled from what the repository shows, the requirements input folder and the team's plugin settings. Run once per project.
disable-model-invocation: true
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plumbline.sh *)
---

Set this project up for plumbline. Run the commands exactly as written; the
script creates the branch, checks the files and opens the pull request.

1. Run `"${CLAUDE_PLUGIN_ROOT}"/scripts/plumbline.sh begin init`. If it fails,
   show the user the message and stop.
2. Run `"${CLAUDE_PLUGIN_ROOT}"/scripts/plumbline.sh init`. It copies the default
   standards into `docs/standards/` and never overwrites an existing file.
3. Merge the keys from `${CLAUDE_PLUGIN_ROOT}/templates/settings-snippet.json`
   into `.claude/settings.json` (create the file if needed). Keep every key that
   is already there. This makes the plugin load for everyone on the team.
4. Launch `plumbline:standards-surveyor` with: "Fill the standards files for
   this repository, following your instructions. Files just created from
   templates (edit only these): <the paths step 2 printed as 'created'>.
   What the user said: $ARGUMENTS". If step 2 created nothing, skip this step.
5. Run `"${CLAUDE_PLUGIN_ROOT}"/scripts/plumbline.sh lint init`. If it reports
   errors, send them to the surveyor to fix. At most 2 tries; then go on and
   mention the errors in your report.
6. Run `"${CLAUDE_PLUGIN_ROOT}"/scripts/plumbline.sh finish init "plumbline: project setup"`.

Then tell the user, in a few lines:
- the pull request link (or the branch, if no PR was opened)
- what was filled from the repository, and which lines of `stack.md` are
  still empty and need them
- that rows marked `example: confirm or delete` and the generic rules are
  defaults to adjust in the same PR
- next: merge the PR, put the requirement sources in `docs/req/input/` as
  `.md` or `.txt`, then run `/plumbline:req-register`.
