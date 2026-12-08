#!/bin/sh
# PreToolUse hook used by `task.sh run`: stops a step from changing files it
# may not change, before it happens, and tells the model why.
#
# It catches honest mistakes early and saves rounds. It is not the
# enforcement: a build command can run anything, so task.sh checks the result
# after every step (frozen tests in green, reviewer edits reverted, state kept
# outside the working tree).
#
# PLUMBLINE_GUARD (set by task.sh per step):
#   tests   writer plans and writes tests: not the task, the standards or .git
#   code    writer implements: also not tests or the plan
#   review  test reviewer: no writes at all
#   proof   code reviewer: only new *ProofTest files under src/test
# Unset: the hook does nothing. Exit 2 blocks the call; stderr goes to the model.

mode=${PLUMBLINE_GUARD:-}
[ -n "$mode" ] || exit 0
input=$(cat)

blocked() {
  printf 'plumbline: %s\n' "$1" >&2
  exit 2
}

# lower case, forward and single slashes, no "./" parts: SRC//test/./X -> src/test/x
norm() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr '\\' '/' | sed -e 's#//*#/#g' -e 's#/\./#/#g' -e 's#^\./##'; }

check_path() { # check_path <normalised path>
  case "$1" in *..*) blocked "use a plain path without '..': $1" ;; esac
  case "$1" in
    .git/*|*/.git/*) blocked "the .git folder is off limits." ;;
    docs/standards/*|*/docs/standards/*) blocked "company standards are not changed by a task." ;;
    docs/tasks/*/task.md|*/docs/tasks/*/task.md) blocked "task.md is the contract and is not edited by the run." ;;
  esac
  case "$mode" in
    code)
      case "$1" in
        src/test/*|*/src/test/*) blocked "tests are frozen during implementation. If a frozen test is wrong, stop and reply with status \"dispute\"." ;;
        docs/tasks/*/plan.md|*/docs/tasks/*/plan.md) blocked "the plan is fixed during implementation." ;;
      esac ;;
    review) blocked "the test reviewer only reads. Report findings in your answer." ;;
    proof)
      case "$1" in
        src/test/*prooftest.java|*/src/test/*prooftest.java|src/test/*prooftest.kt|*/src/test/*prooftest.kt) : ;;
        *) blocked "the code reviewer may only create *ProofTest files under src/test. Report everything else as a finding." ;;
      esac ;;
  esac
}

# Edit, Write, MultiEdit, NotebookEdit: the target path
path=$(printf '%s' "$input" | sed -n -e 's/.*"file_path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' -e 's/.*"notebook_path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
if [ -n "$path" ]; then
  check_path "$(norm "$path")"
  exit 0
fi

# Bash: a best-effort check for commands that write files
cmd=$(printf '%s' "$input" | sed -n 's/.*"command"[[:space:]]*:[[:space:]]*"\(.*\)".*/\1/p' | head -n 1 |
  sed -e 's/[0-9]*>&[0-9]//g' -e 's#[0-9]*>[[:space:]]*/dev/null##g')
[ -n "$cmd" ] || exit 0
lc=$(norm "$cmd")
writes=""
case "$lc" in
  *'>'*|*'sed -i'*|*'perl -i'*|*' rm '*|rm\ *|*' mv '*|mv\ *|*' cp '*|cp\ *|*tee\ *|*'git checkout'*|*'git restore'*|*'git rm'*|*'git apply'*|*'git stash'*|*'--output'*) writes=yes ;;
esac
[ -n "$writes" ] || exit 0
case "$mode" in review|proof) blocked "reviewers do not change files from the shell: $cmd" ;; esac
case "$lc" in
  *.git/*|*docs/standards/*|*task.md*) blocked "this command writes to a protected path: $cmd" ;;
esac
if [ "$mode" = code ]; then
  case "$lc" in *src/test*|*plan.md*) blocked "tests and the plan are frozen during implementation: $cmd" ;; esac
fi
exit 0
