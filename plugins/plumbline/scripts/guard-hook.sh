#!/bin/sh
# PreToolUse hook used by `task.sh run` while the writer implements a task:
# blocks edits to frozen tests, company standards and the task's own contract,
# before they happen. task.sh green checks the same thing afterwards.
#
# Active only when PLUMBLINE_GUARD=code (set by task.sh for that step).
# Exit 2 blocks the call; the message on stderr goes back to the model.

[ "${PLUMBLINE_GUARD:-}" = code ] || exit 0
input=$(cat)

blocked() {
  printf 'plumbline: %s is frozen during implementation. If a frozen test is wrong, stop and reply with status "dispute".\n' "$1" >&2
  exit 2
}

protected() { # protected <path>: is it off limits?
  case "$1" in
    *src/test/*|*docs/standards/*) return 0 ;;
    *docs/tasks/*/task.md|*docs/tasks/*/plan.md|*docs/tasks/*/.state) return 0 ;;
  esac
  return 1
}

# Edit, Write, MultiEdit, NotebookEdit: the target path
path=$(printf '%s' "$input" | sed -n -e 's/.*"file_path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' -e 's/.*"notebook_path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
if [ -n "$path" ]; then
  protected "$path" && blocked "$path"
  exit 0
fi

# Bash: block commands that write to a protected path
cmd=$(printf '%s' "$input" | sed -n 's/.*"command"[[:space:]]*:[[:space:]]*"\(.*\)".*/\1/p' | head -n 1 |
  sed -e 's/[0-9]*>&[0-9]//g' -e 's#[0-9]*>[[:space:]]*/dev/null##g')
case "$cmd" in
  *src/test/*|*docs/standards/*|*task.md*|*plan.md*)
    case "$cmd" in
      *'>'*|*'sed -i'*|*'perl -i'*|*' rm '*|rm\ *|*' mv '*|mv\ *|*' cp '*|cp\ *|*tee\ *|*'git checkout'*|*'git restore'*|*'git rm'*)
        blocked "a path in: $cmd" ;;
    esac ;;
esac
exit 0
