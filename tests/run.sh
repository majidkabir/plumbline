#!/bin/sh
# plumbline script tests. Run from anywhere: sh tests/run.sh
# Needs git, awk and a POSIX shell. Uses scratch repos under $TMPDIR and stub
# gh/az commands on PATH; touches nothing else.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
S="$HERE/../plugins/plumbline/scripts"
P="$S/plumbline.sh"
T="$S/task.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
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
out=$(PATH=/usr/bin:/bin; command -v az >/dev/null || pr_open main feature/z t "$TMP/body.md"); rc=$?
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

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
