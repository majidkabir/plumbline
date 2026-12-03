#!/bin/sh
# plumbline task track — deterministic backbone of /plumbline:task.
#
# Takes one task with acceptance criteria to a pull request:
#   plan -> plan review -> failing tests (red) -> test review -> code (green)
#   -> code and security review -> risk score -> pull request.
#
# Everything a model could get wrong or talk its way around is decided here:
# acceptance-criteria coverage, that tests fail before the code exists, that
# tests are not edited once frozen, the build, mutation score, review rounds
# and the risk rules that decide whether the PR needs a senior reviewer.
#
# usage: task.sh <command> [task-id] [arg]
#   check                      policy approved? (used by the gate hook)
#   init                       copy the policy and task template into the project
#   policy  <key>              print a policy value (read from the default branch)
#   setup-begin                branch for /plumbline:task-init
#   setup-finish               commit, push and open the setup PR
#   begin   <id>               create or resume branch plumbline/task-<id>
#   lint    <id> task|plan     format checks
#   review  <id> plan|tests|code|security   check a review, count the round, say what next
#   decide  <id> plan|plan-review|tests|code|security   take every open question's Default
#   red     <id>               tests compile and fail as the plan says (check only)
#   freeze  <id>               after the test review passes: red again, commit, freeze
#   unfreeze <id>              allow one test fix after an upheld dispute
#   green   <id>               frozen tests untouched, all pass, full build, mutation score
#   risk    <id>               score the change against the policy
#   finish  <id> [title]       commit, push, open the pull request
#   abort   <id> <reason>      open a draft PR that names why the run stopped
#   status  <id>               where the task stands
#
# POSIX sh + awk + git. gh is optional (used to open the PR).

set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
PLUGIN_ROOT=$(dirname "$SCRIPT_DIR")
LINT="$SCRIPT_DIR/task-lint.awk"
POLICY=docs/standards/task-policy.conf
TASKS=docs/tasks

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
  [ "$cur" = "plumbline/task-$ID" ] || die "not on branch plumbline/task-$ID (on $cur). Run: task.sh begin $ID"
}

acs()   { awk -v mode=acs -f "$LINT" "$(D)/task.md"; }
rows()  { awk -v mode=rows -f "$LINT" "$(D)/plan.md"; }
files() { awk -v mode=files -f "$LINT" "$(D)/plan.md"; }

changed_since() { # paths changed since <ref>, committed or not, untracked included
  { git diff --name-only "$1" 2>/dev/null; git ls-files --others --exclude-standard; } | sort -u
}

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

destructive_sql() { # lines in new migrations that can lose data or fail on a filled table
  base=$(st_get base)
  for p in $(git diff --name-only --diff-filter=A "$base" HEAD); do
    is_migration "$p" || continue
    grep -niE 'drop[[:space:]]+(table|column|schema|index)|rename[[:space:]]+(to|column)|alter[[:space:]]+column.*[[:space:]]type[[:space:]]|truncate|set[[:space:]]+not[[:space:]]+null|add[[:space:]].*not[[:space:]]+null|delete[[:space:]]+from[^;]*;|update[[:space:]][^;]*;' "$p" 2>/dev/null |
      grep -viE 'default|where' | head -5 | awk -v f="$p" '{ print "`" f ":" $0 "`" }'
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
  br="plumbline/task-$ID"
  cur=$(git rev-parse --abbrev-ref HEAD)
  if [ "$cur" = "$br" ]; then
    say "resuming on $br"
  elif git rev-parse -q --verify "$br" >/dev/null; then
    git switch -q "$br" 2>/dev/null || git checkout -q "$br" || die "could not switch to $br"
    say "resuming on $br"
  else
    dirty=$(changed_since HEAD | while IFS= read -r p; do is_task_doc "$p" || say "$p"; done)
    [ -z "$dirty" ] || die "uncommitted changes outside $(D)/. Commit or stash them first:
$dirty"
    git switch -q -c "$br" "$BASE" 2>/dev/null || git checkout -q -b "$br" "$BASE" || die "could not create $br from $BASE"
    say "branch: $br (from $BASE)"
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
check_proofs() {
  kind=$1; f="$(D)/review-$kind.md"
  list="${TMPDIR:-/tmp}/plumbline-$ID-proofs"
  awk -v mode=proofs -v kind="$kind" -f "$LINT" "$f" > "$list"
  if [ ! -s "$list" ]; then say pass; return; fi
  fz=$(st_get frozen); bad=""
  while IFS="$(printf '\t')" read -r fid cls m; do
    tf=$(test_file_of "$cls")
    if [ -z "$tf" ]; then bad="$bad
  $fid: no source file for $cls"; continue; fi
    [ -n "$fz" ] && git cat-file -e "$fz:$tf" 2>/dev/null && bad="$bad
  $fid: $tf existed before; a proof is a new *ProofTest class"
    grep -q '@SpringBootTest' "$tf" || bad="$bad
  $fid: $tf must be a @SpringBootTest that goes through the real API (MockMvc, WebTestClient, TestRestTemplate or a Kafka topic)"
    grep -qE '@MockBean|@MockitoBean|@SpyBean|@MockitoSpyBean|Mockito\.|@Mock[^a-zA-Z]|[^a-zA-Z]mock\(' "$tf" && bad="$bad
  $fid: $tf uses mocks; a proof runs against real infrastructure (Testcontainers)"
  done < "$list"
  [ -z "$bad" ] || die "proof tests break the rules:$bad
Fix the proof tests or drop the findings, then run review again."

  classes=$(cut -f2 "$list" | sort -u | paste -sd, -)
  cmd=$(fill "$(conf test_compile './mvnw -B -q test-compile')" "$classes" "")
  run proof-compile "$cmd" >&2 || { show_log "$RUN_FAILED_LOG" >&2; die "proof tests do not compile."; }
  glob=$(conf test_reports '*/target/surefire-reports/TEST-*.xml')
  find . -path "$glob" -type f -exec rm -f {} + 2>/dev/null
  run proofs "$(fill "$(conf test_run './mvnw -B -q test -Dtest={tests} -Dsurefire.failIfNoSpecifiedTests=false')" "$classes" "")" >&2 || :
  res="${TMPDIR:-/tmp}/plumbline-$ID-proofres"
  find . -path "$glob" -type f -print | while IFS= read -r x; do cat "$x"; done | awk -v mode=junit -f "$LINT" > "$res"

  proven=0; keep=""
  while IFS="$(printf '\t')" read -r fid cls m; do
    st=$(awk -F'\t' -v c="$cls" -v m="$m" '($1 == c || index($1, c "$") == 1) && ($2 == m || index($2, m "(") == 1 || index($2, m "[") == 1) { s = (s == "fail" ? s : $3) } END { print s }' "$res")
    if [ "$st" = fail ]; then
      proven=$((proven + 1)); keep="$keep $cls"
      printf -- '- %s (%s review): `%s#%s` failed before the fix\n' "$fid" "$kind" "$cls" "$m" >> "$(D)/proofs.md"
      say "proven: $fid ($cls#$m fails)" >&2
    else
      say "dropped: $fid (${st:-did not run}: the proof does not show a problem)" >&2
    fi
  done < "$list"

  for cls in $(cut -f2 "$list" | sort -u); do
    tf=$(test_file_of "$cls")
    case " $keep " in *" $cls "*) git add -- "$tf" ;; *) rm -f "$tf" ;; esac
  done
  if [ "$proven" -gt 0 ]; then
    git diff --cached --quiet || git commit -q -m "test($ID): proof tests for $kind review findings"
    st_set frozen "$(git rev-parse HEAD)"
    say revise
  else
    say pass
  fi
}

cmd_review() { # review <kind>: lint, count the round, say what to do next
  kind=$1
  case "$kind" in plan|tests|code|security) : ;; *) die "review kind must be plan, tests, code or security" ;; esac
  BASE=$(base_ref); on_branch
  rf="$(D)/review-$kind.md"
  [ -f "$rf" ] || die "missing $rf"
  out=$(awk -v mode=review -v kind="$kind" -f "$LINT" "$rf") || { say "$out"; die "the review is not in the required format."; }
  say "$out"
  v=$(printf '%s\n' "$out" | sed -n 's/^verdict: \([a-z]*\).*/\1/p')
  case "$kind" in code|security) if [ "$v" != ask ]; then v=$(check_proofs "$kind") || exit 1; fi ;; esac
  st_set "reviewed_$kind" "$(git rev-parse HEAD)"
  # keep every round's "Needs human" items; a later round overwrites the review file
  awk -v mode=human -v kind="$kind" -f "$LINT" "$rf" | while IFS= read -r h; do
    line="$kind reviewer: $h"
    grep -qxF -- "$line" "$(D)/human.md" 2>/dev/null || printf '%s\n' "$line" >> "$(D)/human.md"
  done
  n=$(( $(st_get "rounds_$kind" | sed 's/^$/0/') + 1 )); st_set "rounds_$kind" "$n"
  max=$(conf max_review_rounds 2)
  case "$v" in
    pass) say "next: proceed" ;;
    ask)  say "next: decide (take each question's Default, record it with: task.sh decide $ID $kind, then revise)" ;;
    revise)
      if [ "$n" -gt "$max" ]; then
        st_set "exhausted_$kind" yes
        say "next: exhausted ($kind review failed $n times; the limit is $max revisions)"
      else
        say "next: revise (round $n of $max). The next $kind review checks only the fix: git diff $(st_get "reviewed_$kind")"
      fi ;;
  esac
}

cmd_decide() { # record the Default of every open question in decisions.md; the run never waits for a person
  src=$1
  case "$src" in plan) f="$(D)/plan.md" ;; plan-review) f="$(D)/review-plan.md" ;; tests|code|security) f="$(D)/review-$src.md" ;;
    *) die "decide from plan, plan-review, tests, code or security" ;; esac
  [ -f "$f" ] || die "missing $f"
  out="$(D)/decisions.md"
  [ -f "$out" ] || printf '# Decisions made without the task owner

The run took the default for each of these instead of waiting. Check them in the pull request.

' > "$out"
  n=0
  awk '/^## /{ s = substr($0, 4) } s == "Questions" && /^- Q-[0-9]+: / { print }' "$f" | while IFS= read -r q; do
    printf '%s (from %s)\n' "$q" "$src" >> "$out"
  done
  n=$(awk '/^## /{ s = substr($0, 4) } s == "Questions" && /^- Q-[0-9]+: / { n++ } END { print n + 0 }' "$f")
  say "recorded $n decision(s) in $out. Tell the agent to apply each Default as a decision and clear its Questions."
}

cmd_red() { # check only: every planned test exists, compiles and fails (or passes) as planned
  BASE=$(base_ref); on_branch; need_task
  [ "$(st_get phase)" = plan ] || [ "$(st_get phase)" = tests ] || die "red runs in the tests phase; the task is in phase $(st_get phase)."
  out=$(cmd_lint plan) || { say "$out"; die "plan.md does not pass its format check."; }
  case "$out" in *" 0 open questions"*) : ;; *) die "plan.md still has open questions. Record them with: task.sh decide $ID plan, and have the planner apply the defaults." ;; esac
  v=$(awk -v mode=review -f "$LINT" "$(D)/review-plan.md" 2>/dev/null | sed -n 's/^verdict: \([a-z]*\).*/\1/p')
  [ "$v" = pass ] || die "the plan review has not passed yet."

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
  v=$(awk -v mode=review -f "$LINT" "$(D)/review-tests.md" 2>/dev/null | sed -n 's/^verdict: \([a-z]*\).*/\1/p')
  [ "$v" = pass ] || die "the test review has not passed yet."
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
  v=$(awk -v mode=review -f "$LINT" "$(D)/review-tests.md" 2>/dev/null | sed -n 's/^verdict: \([a-z]*\).*/\1/p')
  [ "$v" = pass ] || die "the test review has not passed the fixed tests yet."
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
  v=$(awk -v mode=review -f "$LINT" "$(D)/review-tests.md" 2>/dev/null | sed -n 's/^verdict: \([a-z]*\).*/\1/p')
  [ "$v" = pass ] || die "the test review has not passed yet."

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

  sql=$(destructive_sql | paste -sd' ' -)
  [ -n "$sql" ] && add "migration may lose data or lock a large table: $sql"

  mlint=$(conf migration_lint '')
  if [ -n "$mlint" ]; then
    new=$(git diff --name-only --diff-filter=A "$base" HEAD | while IFS= read -r p; do is_migration "$p" && case "$p" in *.sql) say "$p" ;; esac; done | paste -sd' ' -)
    if [ -n "$new" ]; then
      c=$(printf '%s\n' "$mlint" | awk -v f="$new" '{ gsub(/\{files\}/, f); print }')
      if run migration-lint "$c"; then say "ok: migration lint"
      else add "migration lint (squawk) found problems in $new: $(grep -E 'warning|error' "$RUN_FAILED_LOG" | head -5 | tr '\n' ' ')"; fi
    fi
  fi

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
    grep '^- Q-' "$(D)/decisions.md" | sed 's/^- //' > "${TMPDIR:-/tmp}/plumbline-$ID-d"
    while IFS= read -r q; do add "decided without the task owner: $q"; done < "${TMPDIR:-/tmp}/plumbline-$ID-d"
  fi

  for k in plan tests code security; do
    [ "$(st_get "exhausted_$k")" = yes ] && add "the $k review still had blocker or major findings after the last allowed revision"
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
  for k in code security; do
    v=$(awk -v mode=review -f "$LINT" "$(D)/review-$k.md" 2>/dev/null | sed -n 's/^verdict: \([a-z]*\).*/\1/p')
    [ "$v" = pass ] || draft=yes
  done

  body=$(mktemp)
  {
    say "Built by \`/plumbline:task $ID\`. Plan, tests and code were each written by one agent and checked by another."
    [ -n "$draft" ] && { say; say "> **Draft:** the code or security review did not pass within the allowed rounds. See the review files."; }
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
    minors=$(for k in plan tests code security; do f="$(D)/review-$k.md"; [ -f "$f" ] && awk -v mode=minor -f "$LINT" "$f"; done)
    if [ -n "$minors" ]; then
      say "### Minor review notes (not fixed)"
      say
      printf '%s\n' "$minors" | sed 's/^/- /'
      say
    fi
    say "Task, plan and reviews: \`$(D)/\`"
  } > "$body"

  if ! has_remote; then
    say "local mode (no 'origin' remote): branch $cur is ready for review. PR text written to $(D)/pr.md"
    cp "$body" "$(D)/pr.md"; rm -f "$body"; return 0
  fi
  git push -q -u origin "$cur" || die "push failed"
  if command -v gh >/dev/null 2>&1; then
    if [ "$(st_get risk)" = high ]; then label="plumbline: needs senior review"; color=d93f0b
    else label="plumbline: low risk"; color=0e8a16; fi
    gh label create "$label" --color "$color" --force >/dev/null 2>&1 || true
    set -- --base "${BASE#origin/}" --head "$cur" --title "$title" --body-file "$body" --label "$label"
    [ -n "$draft" ] && set -- "$@" --draft
    if url=$(gh pr create "$@" 2>&1); then say "pull request: $url"
    else say "branch pushed, but the PR could not be opened: $url"; fi
  else
    say "gh is not installed: open the PR by hand for $cur. PR text is in $(D)/pr.md"
    cp "$body" "$(D)/pr.md"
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
  { cat "$(D)/risk.md"; say; for k in plan tests code security; do f="$(D)/review-$k.md"; [ -f "$f" ] && { say "### Last $k review"; say; sed '1,/^---$/d' "$f" | sed '1,/^---$/d'; say; }; done; } > "$body"
  label="plumbline: blocked"
  if command -v gh >/dev/null 2>&1; then
    gh label create "$label" --color b60205 --force >/dev/null 2>&1 || true
    if url=$(gh pr create --draft --base "${BASE#origin/}" --head "$cur" --title "$title" --body-file "$body" --label "$label" 2>&1); then say "draft pull request: $url"
    else say "branch pushed, but the PR could not be opened: $url"; fi
  else say "gh is not installed: open a draft PR by hand for $cur."; fi
  rm -f "$body"
}

cmd_status() {
  need_task
  say "task $ID"
  say "  phase:    $(st_get phase)"
  for k in plan tests code security; do
    f="$(D)/review-$k.md"
    if [ -f "$f" ]; then
      v=$(awk -v mode=review -f "$LINT" "$f" 2>/dev/null | sed -n 's/^verdict: //p')
      say "  review $k: ${v:-invalid format} (round $(st_get "rounds_$k"))"
    fi
  done
  [ -n "$(st_get frozen)" ] && say "  tests frozen at $(st_get frozen)"
  [ -n "$(st_get mutation)" ] && say "  mutation: $(st_get mutation)"
  [ -n "$(st_get risk)" ] && say "  risk:     $(st_get risk)"
  :
}

cmd_setup_begin() {
  refresh; BASE=$(base_ref)
  dirty=$(changed_since HEAD)
  [ -z "$dirty" ] || die "uncommitted changes. Commit or stash them first:
$dirty"
  br="plumbline/task-init-$(date +%Y%m%d-%H%M%S)"
  git switch -q -c "$br" "$BASE" 2>/dev/null || git checkout -q -b "$br" "$BASE" || die "could not create $br"
  say "branch: $br (from $BASE)"
}

cmd_setup_finish() {
  BASE=$(base_ref)
  cur=$(git rev-parse --abbrev-ref HEAD)
  case "$cur" in plumbline/task-init-*) : ;; *) die "not on a plumbline/task-init-* branch" ;; esac
  [ -f "$POLICY" ] || die "missing $POLICY"
  git add -A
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
  if command -v gh >/dev/null 2>&1 && url=$(gh pr create --base "${BASE#origin/}" --head "$cur" --title "plumbline: set up the task workflow" --body-file "$body" 2>&1); then
    say "pull request: $url"
  else
    say "branch pushed; open the PR by hand for $cur."
  fi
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
  begin|lint|review|decide|red|freeze|unfreeze|green|risk|finish|abort|status)
    [ -n "$ID" ] || die "usage: task.sh $cmd <task-id>"
    case "$ID" in *[!A-Za-z0-9._-]*) die "task id may only use letters, digits, '.', '_' and '-': $ID" ;; esac
    root
    case "$cmd" in
      begin)    cmd_begin ;;
      lint)     cmd_lint "${3:-}" ;;
      review)   cmd_review "${3:-}" ;;
      decide)   cmd_decide "${3:-}" ;;
      red)      cmd_red ;;
      freeze)   cmd_freeze ;;
      unfreeze) cmd_unfreeze ;;
      green)    cmd_green ;;
      risk)     cmd_risk ;;
      finish)   cmd_finish "${3:-}" ;;
      abort)    cmd_abort "${3:-}" ;;
      status)   cmd_status ;;
    esac ;;
  *) die "usage: task.sh <check|init|policy|setup-begin|setup-finish|begin|lint|review|decide|red|freeze|unfreeze|green|risk|finish|abort|status> [task-id] [arg]" ;;
esac
