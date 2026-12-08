#!/bin/sh
# plumbline script tests. Run from anywhere: sh tests/run.sh
# Needs git, awk, jq and a POSIX shell. Uses scratch repos under $TMPDIR and
# stub gh/az/claude commands on PATH; touches nothing else.
# KEEP=1 sh tests/run.sh keeps the scratch repos and prints where they are.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
S="$HERE/../plugins/plumbline/scripts"
P="$S/plumbline.sh"
T="$S/task.sh"
TMP=$(mktemp -d)
if [ -n "${KEEP:-}" ]; then echo "scratch repos: $TMP"; else trap 'rm -rf "$TMP"' EXIT; fi
pass=0; fail=0
ok()   { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
nok()  { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/     /'; }
check() { if eval "$2"; then ok "$1"; else nok "$1" "${3:-}"; fi; }

new_repo() { # new_repo <dir>: repo with main, a tracked CLAUDE.md, no remote
  rm -rf "$1"; mkdir -p "$1"; cd "$1" || exit 1
  git init -q -b main; git config user.email t@example.com; git config user.name tester
  printf '# team notes\n' > CLAUDE.md; printf 'target/\n' > .gitignore
  git add -A; git commit -qm init
}

# ---------------------------------------------------------------- syntax
for f in "$S"/*.sh; do check "syntax $(basename "$f")" "sh -n '$f'"; done

# ------------------------------------- 1. foreign files are carried over
new_repo "$TMP/r1"
mkdir -p .claude/agents; printf 'x\n' > .claude/agents/x.md; printf 'changed by a hook\n' >> CLAUDE.md
out=$("$P" begin init 2>&1); rc=$?
check "begin init succeeds with foreign changes" "[ $rc -eq 0 ]" "$out"
check "begin reports the carried-over files" "printf '%s' \"\$out\" | grep -q 'carried over 2 changed file'" "$out"
"$P" init >/dev/null 2>&1
mkdir -p .claude; printf '{}\n' > .claude/settings.json
out=$("$P" finish init 2>&1); rc=$?
check "finish init succeeds" "[ $rc -eq 0 ]" "$out"
files=$(git show --name-only --format= HEAD | sort | tr '\n' ' ')
check "commit holds only the step's files" "! printf '%s' '$files' | grep -qE 'CLAUDE.md|agents/x.md' && printf '%s' '$files' | grep -q 'docs/standards/'" "$files"
check "foreign files are still modified and untracked" "git status --porcelain | grep -q '^ M CLAUDE.md' && git status --porcelain | grep -q '^?? .claude/agents/'" "$(git status --porcelain)"

new_repo "$TMP/r2"
printf 'changed by a hook\n' >> CLAUDE.md
"$P" begin init >/dev/null 2>&1
"$P" init >/dev/null 2>&1
printf 'new\n' > stray.txt
out=$("$P" finish init 2>&1); rc=$?
check "finish fails on a foreign file made after begin" "[ $rc -ne 0 ]" "$out"
check "and lists only that file" "printf '%s' \"\$out\" | grep -q 'stray.txt' && ! printf '%s' \"\$out\" | grep -q 'CLAUDE.md'" "$out"
rm stray.txt; printf 'edited during the step\n' >> CLAUDE.md
out=$("$P" finish init 2>&1); rc=$?
check "finish fails when a carried-over file changes after begin" "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'CLAUDE.md'" "$out"

# ------------------------------------------------------- 3. branch prefix
new_repo "$TMP/r3"
git config plumbline.branchPrefix feature/
out=$("$P" begin init 2>&1)
check "begin uses the configured prefix" "git rev-parse --abbrev-ref HEAD | grep -q '^feature/init-[0-9]\\{8\\}-[0-9]\\{6\\}\$'" "$out"
"$P" init >/dev/null 2>&1
out=$("$P" save init 2>&1); rc=$?
check "save accepts the configured prefix" "[ $rc -eq 0 ]" "$out"

# --------------------------------------------- task.sh: carried-over files
new_repo "$TMP/r4"
git config plumbline.branchPrefix feature/
"$T" init >/dev/null; git add -A; git commit -qm policy
printf 'hook\n' >> CLAUDE.md; mkdir -p .claude/skills; printf 's\n' > .claude/skills/s.md
mkdir -p docs/tasks/T1; printf '# T1: x\n\n## Goal\n\ng\n\n## Acceptance criteria\n\n- AC-1: Given a, when b, then c.\n' > docs/tasks/T1/task.md
out=$("$T" begin T1 2>&1); rc=$?
check "task begin succeeds with foreign changes" "[ $rc -eq 0 ] && git rev-parse --abbrev-ref HEAD | grep -qx 'feature/task-T1'" "$out"
check "task begin committed only the task" "[ \"\$(git show --name-only --format= HEAD | grep -v '^docs/tasks/T1/' | wc -l | tr -d ' ')\" = 0 ]" "$(git show --name-only --format= HEAD)"
. "$S/lib.sh"
ch=$(cd "$TMP/r4" && { git diff --name-only HEAD; git ls-files --others --exclude-standard; } | sort -u | snap_filter)
check "carried-over files are filtered out of task changes" "[ -z \"\$ch\" ]" "$ch"

# ------------------------------------------------------------ 2. PR helper
mkdir -p "$TMP/bin"
cat > "$TMP/bin/az" <<'X'
#!/bin/sh
printf '%s\n' "$*" >> "$AZ_LOG"
case "$1 $2 $3" in
  "repos pr create") i=0; for a; do i=$((i+1)); [ "$prev" = "--description" ] && printf '%s' "$a" > "$AZ_DESC"; prev=$a; done
                     printf '42\thttps://dev.azure.com/org/proj/_git/repo\n' ;;
  "repos pr show")   cat "$AZ_DESC" ;;
esac
X
chmod +x "$TMP/bin/az"
new_repo "$TMP/r5"
git remote add origin https://dev.azure.com/org/proj/_git/repo
printf 'line one\n\n- item\n---\nlast line\n' > "$TMP/body.md"
export AZ_LOG="$TMP/az.log" AZ_DESC="$TMP/az.desc"
out=$(PATH="$TMP/bin:$PATH"; pr_open development/main feature/x "My title" "$TMP/body.md" draft "plumbline: low risk"); rc=$?
check "az: PR opened and URL printed" "[ $rc -eq 0 ] && printf '%s' \"\$out\" | grep -q 'https://dev.azure.com/org/proj/_git/repo/pullrequest/42'" "$out"
check "az: create call has branches, title, draft, label" "grep -q 'repos pr create --source-branch feature/x --target-branch development/main --title My title' '$TMP/az.log' && grep -q -- '--draft true' '$TMP/az.log' && grep -q -- '--labels plumbline: low risk' '$TMP/az.log'" "$(cat "$TMP/az.log")"
check "az: multi-line description passed intact" "cmp -s '$TMP/body.md' '$TMP/az.desc' || [ \"\$(printf '%s\n' \"\$(cat '$TMP/az.desc')\")\" = \"\$(cat '$TMP/body.md')\" ]" "$(cat "$TMP/az.desc")"
awk 'BEGIN { for (i = 0; i < 300; i++) print "a line of about forty characters ......." }' > "$TMP/long.md"
: > "$AZ_LOG"; PATH="$TMP/bin:$PATH" pr_open main feature/y t "$TMP/long.md" >/dev/null
len=$(wc -c < "$AZ_DESC" | tr -d ' ')
check "az: long description cut below 4000 characters" "[ $len -lt 4000 ] && grep -q 'Description shortened' '$AZ_DESC'" "length $len"
# a PATH with only the basic tools, so a real az on the machine is hidden
mkdir -p "$TMP/basic"
for t in git awk sed cat mktemp wc tr head rm sh; do ln -sf "$(command -v $t)" "$TMP/basic/$t"; done
out=$(PATH="$TMP/basic"; pr_open main feature/z t "$TMP/body.md"); rc=$?
check "no az: by-hand message, no failure of the caller" "printf '%s' \"\$out\" | grep -q 'open the PR by hand for branch feature/z'" "$out"
git remote set-url origin https://example.com/repo.git
out=$(pr_open main feature/z t "$TMP/body.md"); rc=$?
check "unknown host: by-hand message, returns 1" "[ $rc -eq 1 ] && printf '%s' \"\$out\" | grep -q 'by hand'" "$out"
new_repo "$TMP/r6"
git init -q --bare "$TMP/remote.git"; git remote add origin "$TMP/remote.git"; git push -q origin main 2>/dev/null
"$P" begin init >/dev/null 2>&1; "$P" init >/dev/null 2>&1
out=$("$P" finish init 2>&1); rc=$?
check "finish with no PR CLI for the remote exits 0 and says open by hand" "[ $rc -eq 0 ] && printf '%s' \"\$out\" | grep -q 'by hand'" "$out"

cat > "$TMP/bin/gh" <<'X'
#!/bin/sh
printf '%s\n' "$*" >> "$GH_LOG"
[ "$1 $2" = "pr create" ] && echo https://github.com/o/r/pull/7
exit 0
X
chmod +x "$TMP/bin/gh"; export GH_LOG="$TMP/gh.log"
git remote set-url origin git@github.com:o/r.git
out=$(PATH="$TMP/bin:$PATH"; pr_open main feature/g "T" "$TMP/body.md" draft "plumbline: blocked"); rc=$?
check "gh: PR opened as draft with label" "[ $rc -eq 0 ] && grep -q -- 'pr create --base main --head feature/g --title T --body-file .* --draft --label plumbline: blocked' '$TMP/gh.log' && printf '%s' \"\$out\" | grep -q pull/7" "$(cat "$GH_LOG")"


# ------------------------------------------------ init: stack.md from the repo
new_repo "$TMP/r7"
"$P" begin init >/dev/null 2>&1; "$P" init >/dev/null 2>&1
out=$("$P" lint init 2>&1); rc=$?
check "init lint passes on the untouched template" "[ $rc -eq 0 ]" "$out"
sed -i.bak 's/^- Database:.*/- Database: PostgreSQL 16/' docs/standards/stack.md
out=$("$P" lint init 2>&1); rc=$?
check "init lint rejects a value without a source" "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'Database'" "$out"
sed -i.bak 's/^- Database:.*/- Database: PostgreSQL 16 (source: docker-compose.yml)/' docs/standards/stack.md
out=$("$P" lint init 2>&1); rc=$?
check "init lint accepts a sourced value" "[ $rc -eq 0 ]" "$out"
sed -i.bak '1d' docs/standards/stack.md
out=$("$P" lint init 2>&1); rc=$?
check "init lint rejects removing the marker while lines are empty" "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'marker was removed'" "$out"
rm -f docs/standards/stack.md.bak


# ------------------------------------------------------------ guard hook
G="$S/guard-hook.sh"
g() { printf '%s' "$2" | PLUMBLINE_GUARD=code sh "$G" 2>/dev/null; [ $? -eq "$1" ]; }
check "guard blocks editing a frozen test" "g 2 '{\"tool_input\":{\"file_path\":\"/r/src/test/java/A.java\"}}'"
check "guard blocks editing the plan" "g 2 '{\"tool_input\":{\"file_path\":\"/r/docs/tasks/T1/plan.md\"}}'"
check "guard blocks a shell write to tests" "g 2 '{\"tool_input\":{\"command\":\"sed -i s/a/b/ src/test/A.java\"}}'"
check "guard allows main code and test runs" "g 0 '{\"tool_input\":{\"file_path\":\"/r/src/main/java/A.java\"}}' && g 0 '{\"tool_input\":{\"command\":\"./mvnw test 2>&1 | tail\"}}'"
check "guard is off outside the code step" "printf '%s' '{\"tool_input\":{\"file_path\":\"/r/src/test/A.java\"}}' | sh '$G'"

# ------------------------------------------- task.sh run, end to end (stubbed)
# A fake `claude` plays writer and reviewers; a fake build makes tests fail
# until the code exists. Checks the whole loop: plan and red, a test review
# round, frozen tests, green, proof-gated code review, risk, PR text, metrics.
new_repo "$TMP/r8"
git config plumbline.branchPrefix feature/
mkdir -p tools src/main/java/com/acme src/test/java/com/acme src/main/resources/db/changelog
cat > tools/fake.sh <<'X'
cmd=$1; shift; impl=src/main/java/com/acme/S.java
case "$cmd" in compile) exit 0 ;;
 test) mkdir -p target/surefire-reports; rc=0
   for cls in $(echo "$1" | tr , ' '); do f=src/test/java/$(echo "$cls" | tr . /).java; o=target/surefire-reports/TEST-$cls.xml; echo "<testsuite>" > "$o"
     for m in $(grep -oE 'void [A-Za-z0-9_]+\(' "$f" | sed 's/void //; s/(//'); do fail=0
       grep -q Unsupported "$impl" && fail=1
       case "$m" in *_bug*) grep -q FIXED "$impl" || fail=1 ;; esac
       if [ $fail = 1 ]; then echo "<testcase name=\"$m\" classname=\"$cls\"><failure/></testcase>" >> "$o"; rc=1
       else echo "<testcase name=\"$m\" classname=\"$cls\"/>" >> "$o"; fi
     done; echo "</testsuite>" >> "$o"; done; exit $rc ;;
 build) grep -q Unsupported "$impl" && exit 1
   ls src/test/java/com/acme/*ProofTest.java >/dev/null 2>&1 && ! grep -q FIXED "$impl" && grep -l _bug src/test/java/com/acme/*ProofTest.java >/dev/null 2>&1 && exit 1
   exit 0 ;;
esac
X
cat > "$TMP/bin/fakeclaude" <<'X'
#!/bin/sh
msg=""; sys=""
while [ $# -gt 0 ]; do case "$1" in -p) msg=$2; shift 2 ;; --append-system-prompt-file) sys=$2; shift 2 ;;
  --json-schema|--settings|--allowedTools|--output-format|--permission-mode|--permission-prompts|--resume) shift 2 ;; *) shift ;; esac; done
role=$(basename "$sys" .md); c="$FAKE_DIR/$role"; n=$(( $(cat "$c" 2>/dev/null || echo 0) + 1 )); echo $n > "$c"
echo "$role $n: $msg" | head -1 >> "$FAKE_DIR/log"
out() { printf '{"type":"result","session_id":"s-%s","total_cost_usd":0.25,"structured_output":%s}\n' "$role" "$1"; }
d=docs/tasks/T1
case "$role" in
 writer)
  case "$msg" in
   *"Step: plan and tests"*)
     printf -- '---\ndeliverable: task-plan\n---\n# Plan: x\n\n## Approach\n\na\n\n## Files\n\n- src/main/java/com/acme/S.java · change · x\n\n## Tests\n\n| AC | Test class | Method | Kind | Expect |\n|---|---|---|---|---|\n| AC-1 | com.acme.STest | ac1_x | unit | fail |\n\n## Risks\n\n- none\n\n## Questions\n\n- none\n' > $d/plan.md
     echo 'package com.acme; class STest { @Test void ac1_x() {} }' > src/test/java/com/acme/STest.java
     echo 'package com.acme; class S { void a() { throw new UnsupportedOperationException(); } }' > src/main/java/com/acme/S.java
     out '{"status":"done","summary":"planned","decisions":[{"question":"Is a quantity of 0 valid?","decision":"no, rejected as invalid"}]}' ;;
   *"Proven review findings"*) echo 'package com.acme; class S { void a() { /* FIXED */ } }' > src/main/java/com/acme/S.java; out '{"status":"done","summary":"fixed race"}' ;;
   *"Step: code"*) echo 'package com.acme; class S { void a() { } }' > src/main/java/com/acme/S.java
     printf 'databaseChangeLog:\n  - changeSet:\n      changes:\n        - dropColumn:\n            columnName: legacy\n' > src/main/resources/db/changelog/002-drop.yaml
     out '{"status":"done","summary":"coded"}' ;;
   *) out '{"status":"done","summary":"fixed"}' ;;
  esac ;;
 test-reviewer)
  if [ $n = 1 ]; then out '{"findings":[{"severity":"major","where":"STest","problem":"weak assertion","fix":"assert the code"}],"needs_human":[]}'
  else out '{"findings":[],"needs_human":[]}'; fi ;;
 code-reviewer)
  if [ $n = 1 ]; then
    echo 'package com.acme; @SpringBootTest class RaceProofTest { @Test void lastItem_bug() {} }' > src/test/java/com/acme/RaceProofTest.java
    echo 'package com.acme; @SpringBootTest class BogusProofTest { @Test void imagined() {} }' > src/test/java/com/acme/BogusProofTest.java
    out '{"findings":[{"severity":"major","where":"S.java:1","problem":"race on last item","fix":"lock","proof":"com.acme.RaceProofTest#lastItem_bug"},{"severity":"blocker","where":"S.java:2","problem":"imagined bug","fix":"x","proof":"com.acme.BogusProofTest#imagined"},{"severity":"major","where":"S.java:3","problem":"unproven worry","fix":"y"},{"severity":"minor","where":"S.java:4","problem":"naming","fix":"z"}],"needs_human":[{"kind":"data loss","note":"order lost if DB down"}]}'
  else out '{"findings":[],"needs_human":[]}'; fi ;;
esac
X
chmod +x "$TMP/bin/fakeclaude"
"$T" init >/dev/null
sed -i.bak -e 's#^test_compile .*#test_compile = sh tools/fake.sh compile#' -e 's#^test_run .*#test_run = sh tools/fake.sh test {tests}#' \
  -e 's#^build .*#build = sh tools/fake.sh build#' -e 's#^mutation  .*#mutation = #' -e 's#^api_spec .*#api_spec = #' \
  -e "s#^claude  .*#claude = $TMP/bin/fakeclaude#" docs/standards/task-policy.conf
rm -f docs/standards/task-policy.conf.bak
echo 'package com.acme; class S { void a() { } }' > src/main/java/com/acme/S.java
git add -A; git commit -qm setup
mkdir -p docs/tasks/T1; printf '# T1: x\n\n## Goal\n\ng\n\n## Acceptance criteria\n\n- AC-1: Given a, when b, then c.\n' > docs/tasks/T1/task.md
export FAKE_DIR="$TMP/fake"; mkdir -p "$FAKE_DIR"
out=$("$T" run T1 2>&1); rc=$?
check "run: finishes" "[ $rc -eq 0 ] && git rev-parse --abbrev-ref HEAD | grep -qx feature/task-T1" "$out"
check "run: test review sent the tests back once" "grep -q '^test-reviewer 2' '$FAKE_DIR/log' && [ \"\$(sed -n 's/^rounds_tests=//p' docs/tasks/T1/.state)\" = 2 ]" "$(cat "$FAKE_DIR/log")"
check "run: proven finding kept as a frozen test, made to pass" "git ls-files --error-unmatch src/test/java/com/acme/RaceProofTest.java >/dev/null 2>&1 && grep -q FIXED src/main/java/com/acme/S.java" "$out"
check "run: finding whose proof passes is dropped and its test deleted" "[ ! -e src/test/java/com/acme/BogusProofTest.java ] && printf '%s' \"\$out\" | grep -q 'dropped: com.acme.BogusProofTest'" "$out"
check "run: unproven finding becomes a note, not work" "grep -q 'unproven worry (no proof test)' docs/tasks/T1/pr.md" "$(cat docs/tasks/T1/pr.md 2>/dev/null)"
check "run: decisions, data loss and the Liquibase drop reach the risk report" "grep -q 'Is a quantity of 0 valid' docs/tasks/T1/risk.md && grep -q 'data loss' docs/tasks/T1/risk.md && grep -q '002-drop.yaml' docs/tasks/T1/risk.md" "$(cat docs/tasks/T1/risk.md 2>/dev/null)"
check "run: metrics recorded" "awk -F'\\t' 'NR==2 && \$1==\"T1\" && \$10==\"ready\" && \$4==\"1.25\"' docs/tasks/T1/metrics.tsv | grep -q T1" "$(cat docs/tasks/T1/metrics.tsv 2>/dev/null)"
out=$("$T" stats 2>&1)
check "stats lists the run" "printf '%s' \"\$out\" | grep -q '^T1	'" "$out"

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
