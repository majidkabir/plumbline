#!/bin/sh
# plumbline task track — deterministic backbone of /plumbline:task.
#
# Takes one task with acceptance criteria to a pull request, with no person
# in the loop:
#   writer: plan + failing tests -> test reviewer -> tests frozen
#   writer: code -> build, mutation score, migration checks
#   code reviewer (findings count only with a failing proof test) -> risk -> PR
#
# One writer session does all edits (plan, tests, code, fixes); reviewers run
# with a fresh context and only read. `run` drives every step with `claude -p`
# and structured output; nothing here depends on a model following a script.
# What a model could get wrong or talk its way around is decided here:
# acceptance-criteria coverage, tests that fail before the code exists, frozen
# tests (blocked by a hook while coding, checked again after), the build,
# mutation score, proof for review findings, round limits and the risk rules.
#
# usage: task.sh <command> [task-id] [arg]
#   run     <id>               the whole task, start to pull request (resumable)
#   stats                      runs so far: time, cost, rounds, risk, changed after the PR?
#   check                      policy approved? (used by the gate hook)
#   init                       copy the policy and task template into the project
#   policy  <key>              print a policy value (read from the default branch)
#   setup-begin                branch for /plumbline:task-init
#   setup-finish               commit, push and open the setup PR
#   begin   <id>               create or resume branch <prefix>task-<id> (prefix: git config plumbline.branchPrefix, default plumbline/)
#   lint    <id> task|plan     format checks
#   red     <id>               tests compile and fail as the plan says (check only)
#   freeze  <id>               after the test review passes: red again, commit, freeze
#   green   <id>               frozen tests untouched, all pass, full build, mutation score
#   risk    <id>               score the change against the policy
#   finish  <id> [title]       commit, push, open the pull request
#   abort   <id> <reason>      open a draft PR that names why the run stopped
#   status  <id>               where the task stands
#
# POSIX sh + awk + git + jq, and the claude CLI for `run`. gh (GitHub) or az
# (Azure DevOps) is optional, used to open the PR. Files other tooling keeps changed in the working tree are
# recorded at begin and never committed (see lib.sh).

set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
PLUGIN_ROOT=$(dirname "$SCRIPT_DIR")
LINT="$SCRIPT_DIR/task-lint.awk"
POLICY=docs/standards/task-policy.conf
TASKS=docs/tasks
. "$SCRIPT_DIR/lib.sh"

die() { printf 'plumbline task: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

root() {
  r=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git repository"
  cd "$r" || die "cannot enter $r"
}

has_remote() { git remote get-url origin >/dev/null 2>&1; }
refresh() { if has_remote; then git fetch -q origin 2>/dev/null || true; fi; }

base_ref() {
  if has_remote; then
    b=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)
    if [ -n "$b" ]; then say "$b"; return; fi
    for c in origin/main origin/master; do
      git rev-parse -q --verify "$c" >/dev/null 2>&1 && { say "$c"; return; }
    done
  fi
  for c in main master; do
    git rev-parse -q --verify "$c" >/dev/null 2>&1 && { say "$c"; return; }
  done
  die "no default branch found (expected main or master with at least one commit)"
}

# ---------------------------------------------------------------- policy

# The policy is read from the default branch, not the working tree, so a run
# can never loosen its own rules.
policy_text() { git show "$BASE:$POLICY" 2>/dev/null; }

conf() { # conf <key> [default]
  v=$(policy_text | awk -v k="$1" '
    /^[ \t]*#/ { next }
    { i = index($0, "="); if (!i) next
      key = substr($0, 1, i - 1); gsub(/[ \t]/, "", key)
      if (key == k) { v = substr($0, i + 1); sub(/^[ \t]+/, "", v); sub(/[ \t\r]+$/, "", v); print v; exit } }')
  [ -n "$v" ] && say "$v" || say "${2:-}"
}

conf_all() { # every value of a repeatable key
  policy_text | awk -v k="$1" '
    /^[ \t]*#/ { next }
    { i = index($0, "="); if (!i) next
      key = substr($0, 1, i - 1); gsub(/[ \t]/, "", key)
      if (key == k) { v = substr($0, i + 1); sub(/^[ \t]+/, "", v); sub(/[ \t\r]+$/, "", v); print v } }'
}

fill() { # fill <command> <tests-csv> <classes-csv>
  printf '%s\n' "$1" | awk -v t="$2" -v c="$3" '
    BEGIN { n = split(t, a, ","); g = ""; for (i = 1; i <= n; i++) g = g (g == "" ? "" : " ") "--tests " a[i] }
    { gsub(/\{tests\}/, t); gsub(/\{tests_gradle\}/, g); gsub(/\{classes\}/, c); print }'
}

run() { # run <label> <command>; output to a log, tail shown on failure
  log="${TMPDIR:-/tmp}/plumbline-$ID-$1.log"
  say "running $1: $2"
  if sh -c "$2" >"$log" 2>&1; then return 0; fi
  RUN_FAILED_LOG=$log
  return 1
}

show_log() { say "---- last lines of $1"; tail -n "${2:-60}" "$1"; say "----"; }

# ----------------------------------------------------------------- state

D() { say "$TASKS/$ID"; }
STATE() { say "$TASKS/$ID/.state"; }

st_get() { [ -f "$(STATE)" ] && awk -F= -v k="$1" '$1 == k { v = substr($0, length(k) + 2) } END { print v }' "$(STATE)"; }
st_set() {
  _sf=$(STATE); touch "$_sf"
  awk -F= -v k="$1" -v v="$2" '$1 != k { print } END { print k "=" v }' "$_sf" > "$_sf.tmp" && mv "$_sf.tmp" "$_sf"
}

need_task() {
  [ -f "$(D)/task.md" ] || die "no $(D)/task.md. Copy $TASKS/TEMPLATE.md there and fill it in (goal and acceptance criteria)."
}

on_branch() {
  cur=$(git rev-parse --abbrev-ref HEAD)
  [ "$cur" = "$(branch_prefix)task-$ID" ] || die "not on branch $(branch_prefix)task-$ID (on $cur). Run: task.sh begin $ID"
}

acs()   { awk -v mode=acs -f "$LINT" "$(D)/task.md"; }
rows()  { awk -v mode=rows -f "$LINT" "$(D)/plan.md"; }
files() { awk -v mode=files -f "$LINT" "$(D)/plan.md"; }

changed_raw() { # paths changed since <ref>, committed or not, untracked included
  { git diff --name-only "$1" 2>/dev/null; git ls-files --others --exclude-standard; } | sort -u
}

# The same, minus files that were already changed before begin and are still
# exactly as they were (tooling's files; see lib.sh). These are never checked
# against the task's scope and never committed.
changed_since() { changed_raw "$1" | snap_filter; }

is_test_path() { case "$1" in src/test/*|*/src/test/*) return 0 ;; esac; return 1; }
is_main_src() { case "$1" in src/main/java/*|*/src/main/java/*|src/main/kotlin/*|*/src/main/kotlin/*) return 0 ;; esac; return 1; }
is_task_doc() { case "$1" in "$TASKS/$ID/"*) return 0 ;; esac; return 1; }

fqn_of() { # src/main/java/com/acme/Foo.java -> com.acme.Foo
  printf '%s\n' "$1" | sed -e 's#^.*src/main/java/##' -e 's#^.*src/main/kotlin/##' -e 's#\.java$##' -e 's#\.kt$##' -e 's#/#.#g'
}

test_file_of() { # com.acme.FooTest (or FooTest$Inner) -> its source file, if any
  p=$(printf '%s\n' "${1%%\$*}" | tr . /)
  for f in $(git ls-files -co --exclude-standard | grep -E "(^|/)src/test/(java|kotlin)/$p\.(java|kt)$"); do say "$f"; return; done
}

uniq_classes() { rows | cut -f2 | sed 's/\$.*//' | sort -u | paste -sd, -; }

# Run the plan's tests and compare each with what the plan expects.
# check_rows <phase>: phase "red" uses the plan's expectation, "green" wants all to pass.
check_rows() {
  phase=$1; tests=$(uniq_classes)
  cmd=$(fill "$(conf test_compile './mvnw -B -q test-compile')" "$tests" "")
  run test-compile "$cmd" || { show_log "$RUN_FAILED_LOG"; die "tests do not compile."; }

  glob=$(conf test_reports '*/target/surefire-reports/TEST-*.xml')
  find . -path "$glob" -type f -exec rm -f {} + 2>/dev/null
  cmd=$(fill "$(conf test_run './mvnw -B -q test -Dtest={tests} -Dsurefire.failIfNoSpecifiedTests=false')" "$tests" "")
  run tests "$cmd" || :
  RUN_LOG="${TMPDIR:-/tmp}/plumbline-$ID-tests.log"

  results="${TMPDIR:-/tmp}/plumbline-$ID-results.tsv"
  find . -path "$glob" -type f -print | while IFS= read -r f; do cat "$f"; done | awk -v mode=junit -f "$LINT" > "$results"
  [ -s "$results" ] || { show_log "$RUN_LOG"; die "no test reports found at '$glob'. Check test_run and test_reports in $POLICY."; }

  out=$(rows | awk -F'\t' -v phase="$phase" -v res="$results" '
    BEGIN { while ((getline l < res) > 0) { split(l, x, "\t"); n++; C[n] = x[1]; N[n] = x[2]; S[n] = x[3] } }
    {
      ac = $1; cls = $2; m = $3; want = (phase == "green") ? "pass" : $5
      found = 0; failed = 0; skipped = 0
      for (i = 1; i <= n; i++) {
        if (C[i] != cls && index(C[i], cls "$") != 1) continue
        if (N[i] != m && index(N[i], m "(") != 1 && index(N[i], m "[") != 1) continue
        found++; if (S[i] == "fail") failed++; if (S[i] == "skip") skipped++
      }
      if (!found) { print "error: " ac " " cls "#" m " did not run (missing, misnamed or not picked up by test_run)"; bad = 1; next }
      if (skipped) { print "error: " ac " " cls "#" m " is skipped (@Disabled or an assumption): a skipped test proves nothing"; bad = 1; next }
      if (want == "fail" && !failed) { print "error: " ac " " cls "#" m " passes before the code exists: it does not test the new behaviour"; bad = 1; next }
      if (want == "pass" && failed) { print "error: " ac " " cls "#" m " fails" (phase == "green" ? "" : " but the plan expects it to pass"); bad = 1; next }
      print "ok: " ac " " cls "#" m " " (failed ? "fails" : "passes")
    }
    END { exit bad }')
  rc=$?
  say "$out"
  if [ $rc -ne 0 ]; then
    [ "$phase" = green ] && show_log "$RUN_LOG" 80
    return 1
  fi
  return 0
}

is_migration() { p=$1; for pat in $(conf migrations '*db/migration/*'); do case "$p" in $pat) return 0 ;; esac; done; return 1; }

ver_of() { # V12_1__add_stock.sql -> 12.1 (empty for repeatable/undo migrations)
  b=${1##*/}; case "$b" in V[0-9]*__*) b=${b#V}; b=${b%%__*}; printf '%s\n' "$b" | tr _ . ;; esac
}

ver_gt() { # ver_gt a b: is version a greater than b?
  awk -v a="$1" -v b="$2" 'BEGIN { na = split(a, x, "."); nb = split(b, y, "."); n = na > nb ? na : nb
    for (i = 1; i <= n; i++) { p = x[i] + 0; q = y[i] + 0; if (p > q) exit 0; if (p < q) exit 1 } exit 1 }'
}

# Applied migrations are never edited, and new ones come after the newest one.
check_migrations() {
  base=$(st_get base); bad=""
  git diff --name-status "$base" -- 2>/dev/null > "${TMPDIR:-/tmp}/plumbline-$ID-ns"
  while IFS="$(printf '\t')" read -r st p rest; do
    is_migration "$p" || continue
    [ -n "$(ver_of "$p")" ] || continue   # only versioned Flyway files are immutable
    case "$st" in
      A) : ;;
      *) bad="$bad
  $p: an existing migration was changed or removed. Applied migrations are never edited (checksums fail in every environment). Add a new migration instead." ;;
    esac
  done < "${TMPDIR:-/tmp}/plumbline-$ID-ns"
  newest=""
  for p in $(git ls-tree -r --name-only "$base"); do
    is_migration "$p" || continue; v=$(ver_of "$p"); [ -n "$v" ] || continue
    if [ -z "$newest" ] || ver_gt "$v" "$newest"; then newest=$v; fi
  done
  for p in $(changed_since "$base"); do
    is_migration "$p" || continue
    git cat-file -e "$base:$p" 2>/dev/null && continue
    v=$(ver_of "$p"); [ -n "$v" ] || continue
    [ -z "$newest" ] || ver_gt "$v" "$newest" || bad="$bad
  $p: version $v is not after the newest existing migration ($newest)."
  done
  [ -z "$bad" ] || die "migration check failed:$bad"
  :
}

# Migration changes a senior should look at, for SQL and Liquibase
# YAML/XML/JSON alike: destructive statements in new or changed files, and
# edits to existing changelogs beyond added includes (an edited applied
# changeset fails Liquibase's checksum validation in every environment).
risky_migrations() {
  base=$(st_get base)
  git diff --name-status "$base" HEAD 2>/dev/null | while IFS="$(printf '\t')" read -r st p rest; do
    is_migration "$p" || continue
    case "$st" in
      A) src=$(cat "$p" 2>/dev/null) ;;
      M) src=$(git diff "$base" HEAD -- "$p" | sed -n 's/^+[^+]//p')
         if git diff "$base" HEAD -- "$p" | grep -q '^-[^-]'; then say "\`$p\`: an existing changelog lost or changed lines"; fi
         if git diff "$base" HEAD -- "$p" | sed -n 's/^+[^+]//p' | grep -qviE 'include|^[[:space:]]*(-|<|\}|\]|,)?[[:space:]]*$|databaseChangeLog'; then
           [ -z "$(ver_of "$p")" ] && say "\`$p\`: an existing changelog got new content (if it edits an applied changeset, checksums fail)"
         fi ;;
      *) say "\`$p\`: an existing migration was removed or renamed"; continue ;;
    esac
    printf '%s\n' "$src" | grep -niE 'drop[[:space:]]*(table|column|schema|index)|dropTable|dropColumn|dropIndex|dropForeignKey|rename[[:space:]]+(to|column)|renameTable|renameColumn|alter[[:space:]]+column.*[[:space:]]type[[:space:]]|modifyDataType|truncate|set[[:space:]]+not[[:space:]]+null|addNotNullConstraint|add[[:space:]].*not[[:space:]]+null|nullable:[[:space:]]*false|delete[[:space:]]+from|<delete|- delete:|update[[:space:]][a-z_."]+[[:space:]]+set' 2>/dev/null |
      grep -viE 'default|where' | head -3 | awk -v f="$p" '{ print "`" f ":" $0 "`" }'
  done
}

# --------------------------------------------------------------- commands

cmd_check() {
  refresh; BASE=$(base_ref)
  git cat-file -e "$BASE:$POLICY" 2>/dev/null || {
    printf 'plumbline gate: /plumbline:task is blocked.\n  - %s is not approved yet (not merged into %s). Run /plumbline:task-init, review the PR and merge it.\n' "$POLICY" "$BASE" >&2
    exit 1; }
  say "plumbline gate: OK for task (policy read from $BASE)"
}

cmd_init() {
  mkdir -p docs/standards "$TASKS"
  for pair in "task/task-policy.conf:$POLICY" "task/TEMPLATE.md:$TASKS/TEMPLATE.md" "task/tasks-README.md:$TASKS/README.md"; do
    src="$PLUGIN_ROOT/templates/${pair%%:*}"; dst=${pair#*:}
    if [ -e "$dst" ]; then say "kept    $dst"; else cp "$src" "$dst" && say "created $dst"; fi
  done
}

cmd_begin() {
  refresh; BASE=$(base_ref)
  git cat-file -e "$BASE:$POLICY" 2>/dev/null || die "$POLICY is not merged into $BASE. Run /plumbline:task-init first."
  need_task
  out=$(awk -v mode=task -f "$LINT" "$(D)/task.md") || { say "$out"; die "task.md is not ready. Fix the findings above."; }
  say "$out"
  br="$(branch_prefix)task-$ID"
  cur=$(git rev-parse --abbrev-ref HEAD)
  if [ "$cur" = "$br" ]; then
    snap_refresh "$br"; say "resuming on $br"
  elif git rev-parse -q --verify "$br" >/dev/null; then
    git switch -q "$br" 2>/dev/null || git checkout -q "$br" || die "could not switch to $br"
    snap_refresh "$br"; say "resuming on $br"
  else
    git switch -q -c "$br" "$BASE" 2>/dev/null || git checkout -q -b "$br" "$BASE" \
      || die "could not create $br from $BASE (do your local changes conflict with $BASE?)"
    say "branch: $br (from $BASE)"
    n=$(changed_raw HEAD | while IFS= read -r p; do is_task_doc "$p" || say "$p"; done | snap_take "$br")
    [ "$n" -gt 0 ] && say "carried over $n changed file(s) outside the task, left untouched and never committed"
  fi
  if [ -z "$(st_get base)" ]; then
    st_set base "$(git rev-parse HEAD)"; st_set phase plan
  fi
  git add -- "$(D)/task.md" "$(STATE)"
  git diff --cached --quiet || git commit -q -m "task($ID): task and acceptance criteria"
  say "phase: $(st_get phase)"
}

cmd_lint() {
  need_task
  case "$1" in
    task) awk -v mode=task -f "$LINT" "$(D)/task.md" ;;
    plan) [ -f "$(D)/plan.md" ] || die "missing $(D)/plan.md"
          PL_ACS=$(acs) awk -v mode=plan -f "$LINT" "$(D)/plan.md" ;;
    *) die "lint what? task or plan" ;;
  esac
}

# A code or security finding counts only if its proof test fails now. Proof
# tests are full Spring Boot tests through the service's real entry points,
# with no mocks. Proven ones are committed and frozen (the fix must make them
# pass); findings whose proof passes are dropped, and so are their files.
# Prints the effective verdict: pass or revise.
# ------------------------------------------------------------ claude steps

TMPD() { d="${TMPDIR:-/tmp}/plumbline-$ID"; mkdir -p "$d"; say "$d"; }

# Hook that blocks edits to frozen files while the writer codes (guard-hook.sh).
guard_settings() {
  printf '{"hooks":{"PreToolUse":[{"matcher":"Edit|Write|MultiEdit|NotebookEdit|Bash","hooks":[{"type":"command","command":"sh \\"%s/guard-hook.sh\\""}]}]}}' "$SCRIPT_DIR"
}

add_cost() { # add_cost <key> <usd>: add to a running total in the state
  st_set "$1" "$(awk -v a="$(st_get "$1")" -v b="${2:-0}" 'BEGIN { printf "%.4f", a + b }')"
}

# claude_step <who> <prompt-file> <schema-file> <message> [session-to-resume]
# Runs one headless step. Sets OUT to the structured output (JSON) and SESSION.
claude_step() {
  who=$1; sys=$2; schema=$3; msg=$4; resume=${5:-}
  f="$(TMPD)/$who-$(date +%s).json"
  bin=$(conf claude claude)
  perms=$(conf claude_permissions '--permission-mode acceptEdits --permission-prompts none')
  tools=$(conf claude_tools 'Read,Edit,Write,Glob,Grep,Bash(./mvnw *),Bash(mvn *),Bash(./gradlew *),Bash(gradle *),Bash(git diff *),Bash(git log *),Bash(git status *),Bash(git show *),Bash(ls *),Bash(grep *)')
  set -- -p "$msg" --output-format json --json-schema "$(cat "$schema")" \
    --append-system-prompt-file "$sys" --settings "$(guard_settings)" --allowedTools "$tools"
  [ -n "$resume" ] && set -- "$@" --resume "$resume"
  say "  claude: $who" >&2
  # shellcheck disable=SC2086 # perms is a list of flags
  "$bin" $perms "$@" > "$f" 2> "$f.err" < /dev/null || :
  if ! OUT=$(jq -ce '.structured_output // empty' "$f" 2>/dev/null) || [ -z "$OUT" ]; then
    say "claude returned no structured output ($who): $(jq -r '.result // empty' "$f" 2>/dev/null | head -c 400)$(head -c 400 "$f.err")" >&2
    return 1
  fi
  SESSION=$(jq -r '.session_id // empty' "$f")
  cost=$(jq -r '.total_cost_usd // 0' "$f")
  case "$who" in writer) st_set cost_writer "$cost" ;; *) add_cost cost_reviews "$cost" ;; esac
  return 0
}

# writer <guard> <message>: one step of the single writer session.
writer() {
  PLUMBLINE_GUARD=$1; export PLUMBLINE_GUARD
  claude_step writer "$PLUGIN_ROOT/prompts/writer.md" "$PLUGIN_ROOT/schemas/writer.json" "$2" "$(st_get writer_session)" ||
    claude_step writer "$PLUGIN_ROOT/prompts/writer.md" "$PLUGIN_ROOT/schemas/writer.json" "$2" "$(st_get writer_session)" ||
    { unset PLUMBLINE_GUARD; return 1; }
  unset PLUMBLINE_GUARD
  st_set writer_session "$SESSION"
  printf '%s' "$OUT" | jq -r '.decisions[]? | "- " + .question + " Decided: " + .decision' >> "$(D)/decisions.md.new"
  if [ -s "$(D)/decisions.md.new" ]; then
    [ -f "$(D)/decisions.md" ] || printf '# Decisions made without the task owner\n\nThe run chose these instead of waiting. Check them in the pull request.\n\n' > "$(D)/decisions.md"
    grep -vxF -f "$(D)/decisions.md" "$(D)/decisions.md.new" >> "$(D)/decisions.md" 2>/dev/null || :
  fi
  rm -f "$(D)/decisions.md.new"
  WSTATUS=$(printf '%s' "$OUT" | jq -r '.status')
  WTEXT=$(printf '%s' "$OUT" | jq -r '.dispute // .blocked_reason // .summary // ""')
  st_set writer_steps $(( $(st_get writer_steps | sed 's/^$/0/') + 1 ))
  return 0
}

# review <tests|code> <message>: fresh reviewer; sets VERDICT and FINDINGS (text for the writer)
review() {
  kind=$1; who=code-reviewer; [ "$kind" = tests ] && who=test-reviewer
  claude_step "$who" "$PLUGIN_ROOT/prompts/$who.md" "$PLUGIN_ROOT/schemas/review.json" "$2" ||
    claude_step "$who" "$PLUGIN_ROOT/prompts/$who.md" "$PLUGIN_ROOT/schemas/review.json" "$2" || return 1
  rf="$(D)/review-$kind.json"
  printf '%s\n' "$OUT" | jq . > "$rf"
  st_set "rounds_$kind" $(( $(st_get "rounds_$kind" | sed 's/^$/0/') + 1 ))
  # every round's "needs a person" items, kept for the risk report
  jq -r '.needs_human[]? | .kind + ": " + .note' "$rf" | while IFS= read -r h; do
    line="$kind reviewer: $h"
    grep -qxF -- "$line" "$(D)/human.md" 2>/dev/null || printf '%s\n' "$line" >> "$(D)/human.md"
  done
  jq -r '.findings[]? | select(.severity == "minor") | "- " + .where + ": " + .problem' "$rf" >> "$(D)/notes.md"
  if [ "$kind" = code ]; then check_proofs; else
    FINDINGS=$(jq -r '.findings[]? | select(.severity != "minor") | "- [" + .severity + "] " + .where + ": " + .problem + " Fix: " + .fix' "$rf")
  fi
  if [ -n "$FINDINGS" ]; then VERDICT=revise; else VERDICT=pass; fi
  st_set "verdict_$kind" "$VERDICT"
  say "  $kind review: $VERDICT"
}

# A code finding counts only if its proof test fails now. Proof tests are full
# Spring Boot tests through the real entry points, with no mocks. Proven ones
# are committed and frozen (the fix must make them pass); findings whose proof
# passes are dropped and their files deleted; blocker or major findings
# without a proof become notes. Sets FINDINGS to the proven ones.
check_proofs() {
  rf="$(D)/review-code.json"; FINDINGS=""
  pat='^[a-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*\.[A-Z][A-Za-z0-9_]*ProofTest#[A-Za-z_][A-Za-z0-9_]*$'
  jq -r --arg p "$pat" '.findings[]? | select(.severity != "minor") | select((.proof // "") | test($p) | not) | "- " + .where + ": " + .problem + " (no proof test)"' "$rf" >> "$(D)/notes.md"
  list="$(TMPD)/proofs.tsv"
  jq -r --arg p "$pat" '.findings | to_entries[] | select(.value.severity != "minor") | select((.value.proof // "") | test($p)) | [("F-" + ((.key + 1) | tostring)), (.value.proof | split("#")[0]), (.value.proof | split("#")[1])] | @tsv' "$rf" > "$list"
  [ -s "$list" ] || return 0
  fz=$(st_get frozen); keep=""
  while IFS="$(printf '\t')" read -r fid cls m; do
    tf=$(test_file_of "$cls"); why=""
    if [ -z "$tf" ]; then why="no source file for $cls"
    elif [ -n "$fz" ] && git cat-file -e "$fz:$tf" 2>/dev/null; then why="$tf existed before; a proof is a new class"
    elif ! grep -q '@SpringBootTest' "$tf"; then why="not a @SpringBootTest through the real API"
    elif grep -qE '@MockBean|@MockitoBean|@SpyBean|@MockitoSpyBean|Mockito\.|@Mock[^a-zA-Z]|[^a-zA-Z]mock\(' "$tf"; then why="uses mocks"
    fi
    if [ -n "$why" ]; then
      printf -- '- %s: %s (proof rejected: %s)\n' "$fid" "$(jq -r --arg c "$cls" '.findings[] | select((.proof // "") | startswith($c)) | .problem' "$rf" | head -1)" "$why" >> "$(D)/notes.md"
      awk -F'\t' -v c="$cls" '$2 != c' "$list" > "$list.tmp" && mv "$list.tmp" "$list"
    fi
  done < "$list"
  [ -s "$list" ] || return 0
  classes=$(cut -f2 "$list" | sort -u | paste -sd, -)
  run proof-compile "$(fill "$(conf test_compile './mvnw -B -q test-compile')" "$classes" "")" >&2 || { show_log "$RUN_FAILED_LOG" >&2; say "  proof tests do not compile: all dropped" >&2; : > "$list"; }
  glob=$(conf test_reports '*/target/surefire-reports/TEST-*.xml')
  find . -path "$glob" -type f -exec rm -f {} + 2>/dev/null
  [ -s "$list" ] && { run proofs "$(fill "$(conf test_run './mvnw -B -q test -Dtest={tests} -Dsurefire.failIfNoSpecifiedTests=false')" "$classes" "")" >&2 || :; }
  res="$(TMPD)/proofres.tsv"
  find . -path "$glob" -type f -print | while IFS= read -r x; do cat "$x"; done | awk -v mode=junit -f "$LINT" > "$res"
  while IFS="$(printf '\t')" read -r fid cls m; do
    st=$(awk -F'\t' -v c="$cls" -v m="$m" '($1 == c || index($1, c "$") == 1) && ($2 == m || index($2, m "(") == 1 || index($2, m "[") == 1) { s = (s == "fail" ? s : $3) } END { print s }' "$res")
    if [ "$st" = fail ]; then
      keep="$keep $cls"
      printf -- '- `%s#%s` failed before the fix\n' "$cls" "$m" >> "$(D)/proofs.md"
      FINDINGS="$FINDINGS
$(jq -r --arg c "$cls#$m" '.findings[] | select(.proof == $c) | "- [" + .severity + "] " + .where + ": " + .problem + " Fix: " + .fix + " (proven by " + .proof + ", which must pass)"' "$rf")"
      say "  proven: $cls#$m" >&2
    else
      say "  dropped: $cls#$m (${st:-did not run}: shows no problem)" >&2
    fi
  done < "$list"
  for cls in $(cut -f2 "$list" | sort -u); do
    tf=$(test_file_of "$cls")
    case " $keep " in *" $cls "*) git add -- "$tf" ;; *) rm -f "$tf" ;; esac
  done
  if [ -n "$keep" ]; then
    git diff --cached --quiet || git commit -q -m "test($ID): proof tests for code review findings"
    st_set frozen "$(git rev-parse HEAD)"
  fi
  FINDINGS=$(printf '%s\n' "$FINDINGS" | sed '/^$/d')
}

cmd_red() { # check only: every planned test exists, compiles and fails (or passes) as planned
  BASE=$(base_ref); on_branch; need_task
  [ "$(st_get phase)" = plan ] || [ "$(st_get phase)" = tests ] || die "red runs in the tests phase; the task is in phase $(st_get phase)."
  out=$(cmd_lint plan) || { say "$out"; die "plan.md does not pass its format check."; }
  case "$out" in *" 0 open questions"*) : ;; *) die "plan.md still has open questions. Settle each with the safest reading, write it in the Approach, set Questions to '- none' and report it under decisions." ;; esac

  # write scope: tests, plus the new main files the plan lists (stubs that let tests compile)
  base=$(st_get base); bad=""
  plan_files=$(files | cut -f1)
  for p in $(changed_since "$base"); do
    is_task_doc "$p" && continue
    is_test_path "$p" && continue
    printf '%s\n' "$plan_files" | grep -qxF "$p" && continue
    bad="$bad
  $p"
  done
  [ -z "$bad" ] && : || die "the test phase changed files that are neither tests nor listed in the plan:$bad"

  # every planned test exists, carries its AC, and is named for it
  miss=$(rows | while IFS="$(printf '\t')" read -r ac cls m kind ex; do
    tf=$(test_file_of "$cls")
    if [ -z "$tf" ]; then say "  $ac: no source file for $cls under src/test"; continue; fi
    grep -q "$m" "$tf" || say "  $ac: $tf has no method $m"
  done)
  [ -z "$miss" ] || die "planned tests are missing:
$miss"

  st_set phase tests
  check_rows red || die "the failing-test check did not pass. Fix the tests, not the expectation."
  say "red: every planned test behaves as planned."
}

cmd_freeze() { # after the test review passes: check red again, commit, freeze
  BASE=$(base_ref); on_branch; need_task
  if [ "$(st_get phase)" = dispute ]; then refreeze; return; fi
  [ "$(st_get verdict_tests)" = pass ] || die "the test review has not passed yet."
  ( cmd_red ) || exit 1
  for p in $(changed_since HEAD); do git add -- "$p"; done
  git commit -q -m "test($ID): failing tests for every acceptance criterion" || die "nothing to commit"
  st_set frozen "$(git rev-parse HEAD)"; st_set phase code
  git add -- "$(STATE)"; git commit -q -m "task($ID): freeze tests"
  say "tests frozen at $(st_get frozen). From here, test files can only change after an upheld dispute."
}

cmd_unfreeze() {
  BASE=$(base_ref); on_branch
  n=$(st_get disputes); n=${n:-0}
  [ "$n" -lt 1 ] || die "the tests were already unfrozen once. A second dispute needs a person: say so in the PR."
  [ -n "$(st_get frozen)" ] || die "the tests are not frozen."
  st_set disputes $((n + 1)); st_set frozen_before "$(st_get frozen)"; st_set frozen ""; st_set phase dispute
  say "tests unfrozen for one fix. When the test-writer is done and the test review passes again, run freeze."
}

# After an upheld dispute: commit only the fixed test files and freeze again.
# Implementation work in progress stays uncommitted.
refreeze() {
  [ "$(st_get verdict_tests)" = pass ] || die "the test review has not passed the fixed tests yet."
  n=0
  for p in $(changed_since HEAD); do is_test_path "$p" && { git add -- "$p"; n=1; }; done
  [ "$n" = 1 ] || die "no test file changed since the dispute."
  git commit -q -m "test($ID): fix disputed test" || die "nothing to commit"
  st_set frozen "$(git rev-parse HEAD)"; st_set phase code
  git add -- "$(STATE)"; git commit -q -m "task($ID): refreeze tests"
  say "tests frozen again at $(st_get frozen)."
}

cmd_green() {
  BASE=$(base_ref); on_branch; need_task
  fz=$(st_get frozen)
  [ -n "$fz" ] || die "tests are not frozen yet. Run red first."
  [ "$(st_get verdict_tests)" = pass ] || die "the test review has not passed yet."

  bad=""
  for p in $(changed_since "$fz"); do
    if is_test_path "$p"; then bad="$bad
  $p (test file: frozen)"
    else case "$p" in
      docs/standards/*) bad="$bad
  $p (company standards are not changed by a task)" ;;
      "$(D)/task.md"|"$(D)/plan.md") bad="$bad
  $p (approved for this run; raise a dispute instead)" ;;
    esac; fi
  done
  [ -z "$bad" ] || die "the implementation changed files it may not touch. Revert them:$bad"

  check_migrations
  check_rows green || die "planned tests still fail."

  cmd=$(conf build './mvnw -B -q verify')
  run build "$cmd" || { show_log "$RUN_FAILED_LOG" 80; die "the full build fails (this includes every existing test, ArchUnit rules and static checks)."; }
  say "ok: full build passes"

  checks="$(D)/checks.md"
  {
    say "| Check | Result |"
    say "|---|---|"
    say "| Every acceptance criterion has a test | yes ($(rows | cut -f1 | sort -u | wc -l | tr -d ' ') criteria, $(rows | wc -l | tr -d ' ') tests) |"
    say "| New tests failed before the code existed | yes (frozen at \`$(printf '%.10s' "$fz")\`) |"
    say "| Frozen tests unchanged by the implementation | yes |"
    say "| Planned tests pass | yes |"
    say "| Full build (\`$cmd\`) | passes |"
  } > "$checks"

  mcmd=$(conf mutation '')
  classes=$(changed_since "$(st_get base)" | while IFS= read -r p; do is_main_src "$p" && [ -f "$p" ] && fqn_of "$p"; done | sort -u | paste -sd, -)
  if [ -z "$mcmd" ]; then
    st_set mutation off
    say "| Mutation score | not configured |" >> "$checks"
    say "warn: mutation testing is not configured in $POLICY"
  elif [ -z "$classes" ]; then
    st_set mutation none
    say "| Mutation score | no main classes changed |" >> "$checks"
  else
    rglob=$(conf mutation_report '*/target/pit-reports/mutations.xml')
    find . -path "$rglob" -type f -exec rm -f {} + 2>/dev/null
    tests=$(rows | cut -f2 | sed 's/\$.*//' | sort -u | paste -sd, -)
    if run mutation "$(fill "$mcmd" "$tests" "$classes")"; then
      rep=$(find . -path "$rglob" -type f | head -1)
      [ -n "$rep" ] || die "mutation testing ran but no report at '$rglob'."
      res=$(awk -v mode=pit -f "$LINT" "$rep")
      total=$(printf '%s\n' "$res" | sed -n 's/^total //p'); det=$(printf '%s\n' "$res" | sed -n 's/^detected //p')
      min=$(conf mutation_min 70)
      if [ "$total" -eq 0 ]; then
        st_set mutation none; say "| Mutation score | no mutants in changed classes |" >> "$checks"
      else
        score=$((det * 100 / total)); st_set mutation "$score"
        if [ "$score" -ge "$min" ]; then mark="meets $min%"; else mark="**below $min%**"; fi
        say "| Mutation score (changed classes) | $score% ($det of $total mutants killed), $mark |" >> "$checks"
        say "ok: mutation score $score% (minimum $min%)"
        surv=$(printf '%s\n' "$res" | sed -n 's/^survived //p')
        if [ -n "$surv" ]; then
          { say; say "Surviving mutants (code the tests would not notice breaking):"; say
            printf '%s\n' "$surv" | head -30 | sed 's/^/- /'; } >> "$checks"
        fi
      fi
    else
      show_log "$RUN_FAILED_LOG" 40
      st_set mutation error
      say "| Mutation score | the mutation run failed |" >> "$checks"
      say "warn: the mutation run failed; recorded as a risk"
    fi
  fi

  for p in $(changed_since HEAD); do git add -- "$p"; done
  st_set phase review; git add -- "$(STATE)"
  git diff --cached --quiet || git commit -q -m "feat($ID): implementation"
  say "green: done. Checks written to $checks"
}

cmd_risk() {
  BASE=$(base_ref); on_branch; need_task
  base=$(st_get base); reasons=""
  add() { reasons="$reasons
- $1"; }

  changed=$(git diff --name-only "$base" HEAD | while IFS= read -r p; do is_task_doc "$p" || say "$p"; done)

  conf_all human_path | while IFS= read -r rule; do
    pat=$(printf '%s' "${rule%%|*}" | sed 's/[ \t]*$//'); why=$(printf '%s' "${rule#*|}" | sed 's/^[ \t]*//')
    [ "$pat" = "$rule" ] && why="matches $pat"
    hit=$(printf '%s\n' "$changed" | while IFS= read -r p; do [ -n "$p" ] || continue; case "$p" in $pat) say "\`$p\`" ;; esac; done | paste -sd' ' -)
    [ -n "$hit" ] && say "$why: $hit"
  done > "${TMPDIR:-/tmp}/plumbline-$ID-paths"
  while IFS= read -r r; do add "$r"; done < "${TMPDIR:-/tmp}/plumbline-$ID-paths"

  lines=$(git diff --numstat "$base" HEAD | awk -v d="$TASKS/$ID/" 'index($3, d) != 1 && $1 != "-" { s += $1 + $2 } END { print s + 0 }')
  max=$(conf max_changed_lines 400)
  [ "$lines" -gt "$max" ] && add "large change: $lines lines changed (limit $max)"

  plan_files=$(files | cut -f1)
  outside=$(printf '%s\n' "$changed" | while IFS= read -r p; do
    [ -n "$p" ] || continue; is_test_path "$p" && continue
    printf '%s\n' "$plan_files" | grep -qxF "$p" || say "\`$p\`"; done | paste -sd' ' -)
  [ -n "$outside" ] && add "changed files the plan did not list: $outside"

  min=$(conf mutation_min 70); ms=$(st_get mutation)
  case "$ms" in
    off) add "mutation testing is not configured, so test strength is unmeasured" ;;
    error) add "the mutation run failed, so test strength is unmeasured" ;;
    ''|none) : ;;
    *) [ "$ms" -lt "$min" ] && add "weak tests: mutation score $ms% is below $min% (surviving mutants are listed under Checks)" ;;
  esac

  mig=$(risky_migrations | paste -sd' ' -)
  [ -n "$mig" ] && add "migration needs a look (data loss, locks or checksums): $mig"

  spec=$(conf api_spec ''); dcmd=$(conf api_diff '')
  if [ -n "$spec" ] && [ -n "$dcmd" ] && git cat-file -e "$base:$spec" 2>/dev/null && ! git diff --quiet "$base" HEAD -- "$spec"; then
    old="$(D)/.api-base-${spec##*/}"
    git show "$base:$spec" > "$old"
    c=$(printf '%s\n' "$dcmd" | awk -v o="$old" -v n="$spec" '{ gsub(/\{old\}/, o); gsub(/\{new\}/, n); print }')
    if run api-diff "$c"; then say "ok: API change is backward compatible"
    else add "breaking API change in \`$spec\` (openapi-diff): existing clients may fail. Details: $(tail -n 5 "$RUN_FAILED_LOG" | tr '\n' ' ')"; fi
    rm -f "$old"
  fi

  grep -q '^Source: .*acceptance criteria drafted by the run' "$(D)/task.md" 2>/dev/null &&
    add "the issue had no acceptance criteria; the run drafted them: check them in \`$(D)/task.md\`"

  if [ -f "$(D)/decisions.md" ]; then
    grep '^- ' "$(D)/decisions.md" | sed 's/^- //' > "${TMPDIR:-/tmp}/plumbline-$ID-d"
    while IFS= read -r q; do add "decided without the task owner: $q"; done < "${TMPDIR:-/tmp}/plumbline-$ID-d"
  fi

  for k in tests code; do
    [ "$(st_get "exhausted_$k")" = yes ] && add "the $k review still had proven blocker or major findings after the last allowed revision"
  done
  if [ -f "$(D)/human.md" ]; then
    while IFS= read -r h; do add "$h"; done < "$(D)/human.md"
  fi
  [ -n "$(st_get disputes | sed 's/^0$//')" ] && add "a test was changed after freezing, after an upheld dispute: check the test still matches its acceptance criterion"

  if [ -n "$reasons" ]; then level=high; else level=low; fi
  st_set risk "$level"
  {
    say "**Risk: $(printf '%s' "$level" | tr a-z A-Z)**"
    say
    if [ "$level" = high ]; then
      say "A senior should look at these points. Everything else was checked automatically."
      say "$reasons"
    else
      say "No policy rule fired. Tests, build, scope and reviews passed automatically."
    fi
  } > "$(D)/risk.md"
  cat "$(D)/risk.md"
}

cmd_finish() {
  title=${1:-}
  BASE=$(base_ref); on_branch; need_task
  [ -f "$(D)/risk.md" ] || die "run risk first."
  [ -n "$title" ] || title=$(sed -n '1s/^# *//p' "$(D)/task.md")
  for p in $(changed_since HEAD); do
    is_test_path "$p" && [ -n "$(st_get frozen)" ] && die "uncommitted test changes after freezing: $p"
    git add -- "$p"
  done
  st_set phase done; git add -- "$(STATE)"
  git diff --cached --quiet || git commit -q -m "task($ID): reviews and risk report"
  cur=$(git rev-parse --abbrev-ref HEAD)

  draft=""
  [ "$(st_get verdict_code)" = pass ] || draft=yes

  body=$(mktemp)
  {
    say "Built by \`/plumbline:task $ID\`. One agent wrote plan, tests and code; separate agents reviewed the tests before they were frozen and the code after it passed the build."
    [ -n "$draft" ] && { say; say "> **Draft:** the code review still had proven findings after the allowed rounds. See \`review-code.json\`."; }
    say
    cat "$(D)/risk.md"
    say
    say "### Acceptance criteria and their tests"
    say
    say "| AC | Test | Before code | After code |"
    say "|---|---|---|---|"
    rows | awk -F'\t' '{ print "| " $1 " | `" $2 "#" $3 "` | " ($5 == "fail" ? "failed" : "passed") " | passes |" }'
    say
    say "### Checks"
    say
    cat "$(D)/checks.md"
    if [ -f "$(D)/proofs.md" ]; then
      say; say "Review findings proven by a failing test, then fixed (the tests stay as regression tests):"; say
      cat "$(D)/proofs.md"
    fi
    say
    if [ -s "$(D)/notes.md" ]; then
      say "### Review notes (not proven, not fixed, no follow-up needed)"
      say
      sort -u "$(D)/notes.md" | head -20
      say
    fi
    say "Task, plan and reviews: \`$(D)/\`"
  } > "$body"

  if ! has_remote; then
    say "local mode (no 'origin' remote): branch $cur is ready for review. PR text written to $(D)/pr.md"
    cp "$body" "$(D)/pr.md"; rm -f "$body"; return 0
  fi
  git push -q -u origin "$cur" || die "push failed"
  if [ "$(st_get risk)" = high ]; then label="plumbline: needs senior review"; else label="plumbline: low risk"; fi
  if ! pr_open "${BASE#origin/}" "$cur" "$title" "$body" "$draft" "$label"; then
    cp "$body" "$(D)/pr.md"
    say "PR text is in $(D)/pr.md"
  fi
  rm -f "$body"
}

cmd_abort() { # the run cannot produce a correct change: open a draft PR that names the problem
  reason=${1:-"the run stopped"}
  BASE=$(base_ref); on_branch; need_task
  st_set phase blocked
  printf '**Blocked:** %s\n\nThe run stopped here instead of guessing. The task folder has the plan, reviews and test output so far.\n' "$reason" > "$(D)/risk.md"
  for p in $(changed_since HEAD); do git add -- "$p"; done
  git diff --cached --quiet || git commit -q -m "task($ID): blocked: $reason"
  cur=$(git rev-parse --abbrev-ref HEAD)
  title="[blocked] $(sed -n '1s/^# *//p' "$(D)/task.md")"
  if ! has_remote; then say "local mode: branch $cur holds the blocked run."; return 0; fi
  git push -q -u origin "$cur" || die "push failed"
  body=$(mktemp)
  { cat "$(D)/risk.md"; say; for k in tests code; do f="$(D)/review-$k.json"; [ -f "$f" ] && { say "### Last $k review"; say; jq -r '.findings[]? | "- [" + .severity + "] " + .where + ": " + .problem' "$f"; say; }; done; } > "$body"
  pr_open "${BASE#origin/}" "$cur" "$title" "$body" draft "plumbline: blocked" || say "(open it as a draft)"
  rm -f "$body"
}

# ------------------------------------------------------------------- run

retries() { conf writer_retries 3; }

# try_fix <label> <check-command> <guard>: run a check; on failure hand its
# output to the writer to fix, up to writer_retries times.
try_fix() {
  label=$1; check=$2; guard=$3; n=0
  while :; do
    if out=$( ($check) 2>&1 ); then say "  $label: ok"; return 0; fi
    n=$((n + 1))
    if [ "$n" -gt "$(retries)" ]; then FAIL_OUT=$out; return 1; fi
    say "  $label failed, writer fixes it (try $n)"
    writer "$guard" "Task $ID. Step: fix. The $label check failed:
$(printf '%s\n' "$out" | tail -n 60)" || { FAIL_OUT="the writer step failed"; return 1; }
    [ "$WSTATUS" = blocked ] && { FAIL_OUT="blocked: $WTEXT"; return 1; }
    [ "$WSTATUS" = dispute ] && { DISPUTE=$WTEXT; return 2; }
  done
}

blocked() { # stop the run with a draft PR that names why
  say "blocked: $1"
  st_set result blocked
  cmd_abort "$1"
  metrics
  exit 1
}

tests_reviewed_and_frozen() {
  r=0; max=$(conf max_review_rounds 2)
  while :; do
    review tests "Task $ID. Review the tests listed in docs/tasks/$ID/plan.md against docs/tasks/$ID/task.md." || blocked "the test reviewer returned no result"
    [ "$VERDICT" = pass ] && break
    r=$((r + 1))
    if [ "$r" -gt "$max" ]; then st_set exhausted_tests yes; blocked "the test review still fails after $max revisions:
$FINDINGS"; fi
    writer tests "Task $ID. Step: fix. The test reviewer found:
$FINDINGS" || blocked "the writer step failed"
    try_fix red cmd_red tests || blocked "the tests do not fail as planned: $(printf '%s' "$FAIL_OUT" | tail -n 20)"
  done
  ( cmd_freeze ) || blocked "freezing the tests failed"
}

judge_dispute() { # judge_dispute <text>: 0 if upheld and the test was fixed and frozen again
  review tests "Task $ID. Judge this dispute from the writer about a frozen test, against docs/tasks/$ID/task.md:
$1" || return 1
  upheld=$(jq -r '.upheld // false' "$(D)/review-tests.json")
  st_set verdict_tests pass
  if [ "$upheld" != true ]; then
    DISPUTE_ANSWER="Your dispute was rejected by the test reviewer: the frozen test stands. Make it pass with correct code."
    return 0
  fi
  ( cmd_unfreeze ) || blocked "a second test dispute: a person must decide. Dispute: $1"
  writer tests "Task $ID. Step: fix. Your dispute was upheld. Fix the test as the reviewer says:
$(jq -r '.findings[]? | "- " + .where + ": " + .problem + " Fix: " + .fix' "$(D)/review-tests.json")" || blocked "the writer step failed"
  tests_reviewed_and_frozen
  DISPUTE_ANSWER="Your dispute was upheld and the test fixed. Continue: make the frozen tests pass."
}

code_green() { # writer codes until green, handling one dispute
  while :; do
    try_fix green cmd_green code; rc=$?
    [ $rc -eq 0 ] && return 0
    if [ $rc -eq 2 ]; then
      judge_dispute "$DISPUTE" || blocked "the dispute could not be judged"
      writer code "Task $ID. Step: code. $DISPUTE_ANSWER" || blocked "the writer step failed"
      continue
    fi
    blocked "the build does not pass: $(printf '%s' "$FAIL_OUT" | tail -n 20)"
  done
}

metrics() {
  start=$(st_get started); now=$(date +%s)
  mins=$(( (now - ${start:-$now}) / 60 ))
  cost=$(awk -v a="$(st_get cost_writer)" -v b="$(st_get cost_reviews)" 'BEGIN { printf "%.2f", a + b }')
  {
    printf 'task\tdate\tminutes\tcost_usd\twriter_steps\ttest_rounds\tcode_rounds\tdisputes\trisk\tresult\n'
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$ID" "$(date +%Y-%m-%d)" "$mins" "$cost" \
      "$(st_get writer_steps)" "$(st_get rounds_tests)" "$(st_get rounds_code)" "$(st_get disputes | sed 's/^$/0/')" \
      "$(st_get risk)" "$(st_get result)"
  } > "$(D)/metrics.tsv"
  git add -- "$(D)/metrics.tsv" "$(STATE)" 2>/dev/null
  git diff --cached --quiet || git commit -q -m "task($ID): metrics"
  has_remote && git push -q origin "$(git rev-parse --abbrev-ref HEAD)" 2>/dev/null || :
  say "metrics: $mins min, \$$cost"
}

cmd_run() {
  command -v jq >/dev/null 2>&1 || die "jq is needed for run (https://jqlang.org)"
  refresh; BASE=$(base_ref)
  command -v "$(conf claude claude)" >/dev/null 2>&1 || die "the claude CLI is needed for run"
  cmd_begin
  [ -n "$(st_get started)" ] || st_set started "$(date +%s)"
  phase=$(st_get phase)

  if [ "$phase" = plan ] || [ "$phase" = tests ]; then
    say "== plan and failing tests"
    writer tests "Task $ID. Step: plan and tests. Read docs/tasks/$ID/task.md." || blocked "the writer step failed"
    [ "$WSTATUS" = blocked ] && blocked "$WTEXT"
    try_fix "plan format" "cmd_lint plan" tests || blocked "plan.md is not valid: $FAIL_OUT"
    try_fix red cmd_red tests || blocked "the tests do not fail as planned: $(printf '%s' "$FAIL_OUT" | tail -n 20)"
    say "== test review"
    tests_reviewed_and_frozen
    phase=code
  fi

  if [ "$phase" = code ] || [ "$phase" = dispute ]; then
    say "== code"
    writer code "Task $ID. Step: code. The tests are frozen." || blocked "the writer step failed"
    [ "$WSTATUS" = blocked ] && blocked "$WTEXT"
    if [ "$WSTATUS" = dispute ]; then
      judge_dispute "$WTEXT" || blocked "the dispute could not be judged"
      writer code "Task $ID. Step: code. $DISPUTE_ANSWER" || blocked "the writer step failed"
    fi
    code_green
    phase=review
  fi

  if [ "$phase" = review ]; then
    say "== code review"
    r=0; max=$(conf max_review_rounds 2); since=$(st_get base)
    while :; do
      if [ "$r" -eq 0 ]; then scope="Review the change: git diff $since...HEAD -- . ':!docs/tasks'"
      else scope="Second review: check only the fix, git diff $since..HEAD -- . ':!docs/tasks', and whether the proven findings are fixed."; fi
      head=$(git rev-parse HEAD)
      review code "Task $ID. $scope" || blocked "the code reviewer returned no result"
      [ "$VERDICT" = pass ] && break
      r=$((r + 1))
      [ "$r" -gt "$max" ] && { st_set exhausted_code yes; break; }
      since=$head
      writer code "Task $ID. Step: fix. Proven review findings (their proof tests are frozen and must pass):
$FINDINGS" || blocked "the writer step failed"
      code_green
    done
  fi

  if [ "$(conf security_review no)" = yes ] && [ -z "$(st_get security_review)" ]; then
    say "== built-in /security-review (notes only)"
    f="$(TMPD)/security-review.json"
    "$(conf claude claude)" $(conf claude_permissions '--permission-mode acceptEdits --permission-prompts none') \
      -p "/security-review" --output-format json --allowedTools "Read,Glob,Grep,Bash(git diff *),Bash(git log *),Bash(git show *)" > "$f" 2>/dev/null < /dev/null || :
    sr=$(jq -r '.result // empty' "$f" 2>/dev/null)
    add_cost cost_reviews "$(jq -r '.total_cost_usd // 0' "$f" 2>/dev/null)"
    if [ -n "$sr" ]; then
      printf '%s\n' "$sr" > "$(D)/security-review.md"
      printf -- '- Claude Code /security-review: see `%s` (not proven by a test)\n' "$(D)/security-review.md" >> "$(D)/notes.md"
    fi
    st_set security_review done
  fi

  say "== risk and pull request"
  cmd_risk >/dev/null
  if [ "$(st_get verdict_code)" = pass ]; then st_set result ready; else st_set result draft; fi
  cmd_finish
  metrics
}

# stats: every run on the default branch and on open task branches
cmd_stats() {
  refresh; BASE=$(base_ref); pre=$(branch_prefix)
  printf 'task\tdate\tminutes\tcost_usd\twriter_steps\ttest_rounds\tcode_rounds\tdisputes\trisk\tresult\tchanged_after_pr\n'
  for ref in "$BASE" $(git for-each-ref --format='%(refname:short)' "refs/remotes/origin/${pre}task-*" "refs/heads/${pre}task-*" 2>/dev/null); do
    git ls-tree -r --name-only "$ref" -- "$TASKS" 2>/dev/null | grep '/metrics.tsv$' | while IFS= read -r f; do
      id=$(basename "$(dirname "$f")")
      br="origin/${pre}task-$id"
      changed="?"
      if git rev-parse -q --verify "$br" >/dev/null; then
        mc=$(git log -1 --format=%H --grep "task($id): metrics" "$br" 2>/dev/null)
        [ -n "$mc" ] && changed=$(git rev-list --count "$mc..$br")
      fi
      git show "$ref:$f" | sed -n 2p | awk -v c="$changed" '{ print $0 "\t" c }'
    done
  done | sort -u
}

cmd_status() {
  need_task
  say "task $ID"
  say "  phase:    $(st_get phase)"
  for k in tests code; do
    [ -n "$(st_get "verdict_$k")" ] && say "  review $k: $(st_get "verdict_$k") (round $(st_get "rounds_$k"))"
  done
  [ -n "$(st_get cost_writer)" ] && say "  cost:     writer \$$(st_get cost_writer), reviews \$$(st_get cost_reviews)"
  [ -n "$(st_get frozen)" ] && say "  tests frozen at $(st_get frozen)"
  [ -n "$(st_get mutation)" ] && say "  mutation: $(st_get mutation)"
  [ -n "$(st_get risk)" ] && say "  risk:     $(st_get risk)"
  :
}

cmd_setup_begin() {
  refresh; BASE=$(base_ref)
  br="$(branch_prefix)task-init-$(date +%Y%m%d-%H%M%S)"
  git switch -q -c "$br" "$BASE" 2>/dev/null || git checkout -q -b "$br" "$BASE" \
    || die "could not create $br from $BASE (do your local changes conflict with $BASE?)"
  say "branch: $br (from $BASE)"
  n=$(changed_raw HEAD | snap_take "$br")
  [ "$n" -gt 0 ] && say "carried over $n changed file(s), left untouched and never committed"
  :
}

cmd_setup_finish() {
  BASE=$(base_ref)
  cur=$(git rev-parse --abbrev-ref HEAD)
  pre=$(branch_prefix)
  case "$cur" in "${pre}task-init-"*) : ;; *) die "not on a ${pre}task-init-* branch (on $cur)" ;; esac
  [ -f "$POLICY" ] || die "missing $POLICY"
  for p in $(changed_since HEAD); do git add -A -- "$p"; done
  git diff --cached --quiet && die "nothing to commit"
  git commit -q -m "plumbline: set up the task workflow" || die "commit failed"
  if ! has_remote; then say "local mode: merge $cur into $BASE to approve the setup."; return 0; fi
  git push -q -u origin "$cur" || die "push failed"
  body=$(mktemp)
  {
    say "Sets up \`/plumbline:task\`. **Merging this PR approves the rules every task run is held to.**"
    say
    cat "$PLUGIN_ROOT/templates/review/task-init.md"
  } > "$body"
  pr_open "${BASE#origin/}" "$cur" "plumbline: set up the task workflow" "$body" || :
  rm -f "$body"
}

# ------------------------------------------------------------------ main

cmd=${1:-}; ID=${2:-}
case "$cmd" in
  check) root; cmd_check ;;
  init)  root; cmd_init ;;
  policy) root; refresh; BASE=$(base_ref); [ -n "$ID" ] || die "usage: task.sh policy <key>"; conf "$ID" ;;
  setup-begin)  root; cmd_setup_begin ;;
  setup-finish) root; cmd_setup_finish ;;
  stats) root; cmd_stats ;;
  run|begin|lint|red|freeze|unfreeze|green|risk|finish|abort|status)
    [ -n "$ID" ] || die "usage: task.sh $cmd <task-id>"
    case "$ID" in *[!A-Za-z0-9._-]*) die "task id may only use letters, digits, '.', '_' and '-': $ID" ;; esac
    root
    case "$cmd" in
      run)      cmd_run ;;
      begin)    cmd_begin ;;
      lint)     cmd_lint "${3:-}" ;;
      red)      cmd_red ;;
      freeze)   cmd_freeze ;;
      unfreeze) cmd_unfreeze ;;
      green)    cmd_green ;;
      risk)     cmd_risk ;;
      finish)   cmd_finish "${3:-}" ;;
      abort)    cmd_abort "${3:-}" ;;
      status)   cmd_status ;;
    esac ;;
  *) die "usage: task.sh <run|stats|check|init|policy|setup-begin|setup-finish|begin|lint|red|freeze|unfreeze|green|risk|finish|abort|status> [task-id] [arg]" ;;
esac
