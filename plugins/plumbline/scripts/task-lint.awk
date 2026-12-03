# plumbline task track: format checks and report parsers. One awk program,
# selected with -v mode=...
#
#   task        check docs/tasks/<id>/task.md
#   acs         print the task's AC ids, one per line
#   plan        check plan.md (needs PL_ACS: the task's AC ids)
#   rows        print the plan's test rows: AC <tab> class <tab> method <tab> kind <tab> expect
#   files       print the plan's file list: path <tab> action
#   review      check a review file; prints "verdict: <v>" on success
#   human       print the review's "Needs human" items, one per line
#   minor       print the review's minor findings, one per line
#   proofs      print the review's proven findings: F-n <tab> class <tab> method
#               (with -v kind=code|security, blocker and major findings need a proof test)
#   junit       parse JUnit XML reports: class <tab> name <tab> pass|fail|skip
#   pit         parse a PIT mutations.xml: "total N", "detected N", then survivors
#
# Portable awk only (mawk, BSD awk, gawk).

function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
function err(m)  { print "error: " m; bad = 1 }
function warn(m) { print "warn: " m }
function cell(s) { return trim(s) }
function attr(r, k,    i, q, rest, j) { # value of k="..." or k='...' in r
  i = index(r, " " k "=")
  if (i == 0) return ""
  rest = substr(r, i + length(k) + 2)
  q = substr(rest, 1, 1)
  rest = substr(rest, 2)
  j = index(rest, q)
  if (j == 0) return ""
  return substr(rest, 1, j - 1)
}
function after_gt(r,    i) { i = index(r, ">"); return i ? trim(substr(r, i + 1)) : "" }

BEGIN {
  if (mode == "junit" || mode == "pit") RS = "<"
  if (mode == "plan") {
    n = split(ENVIRON["PL_ACS"], a, "\n")
    for (i = 1; i <= n; i++) if (a[i] != "") { known[a[i]] = 1; order[++nac] = a[i] }
  }
  section = ""; fm = 0; lineno = 0
}

# ------------------------------------------------------------------ junit
mode == "junit" {
  r = $0
  if (r ~ /^testcase[ \t\r\n]/) {
    cls = attr(r, "classname"); name = attr(r, "name"); st = "pass"; open = 1
    if (r ~ /\/>[ \t\r\n]*$/) { print cls "\t" name "\t" st; open = 0 }
    next
  }
  if (!open) next
  if (r ~ /^(failure|error)[ \t\r\n>\/]/) st = "fail"
  else if (r ~ /^skipped[ \t\r\n>\/]/ && st == "pass") st = "skip"
  else if (r ~ /^\/testcase/) { print cls "\t" name "\t" st; open = 0 }
  next
}

# -------------------------------------------------------------------- pit
mode == "pit" {
  r = $0
  if (r ~ /^mutation[ \t\r\n]/) {
    total++; inm = 1; mc = ""; ln = ""; ds = ""
    det = (r ~ /detected=.true./) ? 1 : 0
    pst = attr(r, "status")
    detected += det
    next
  }
  if (!inm) next
  if (r ~ /^mutatedClass>/) mc = after_gt(r)
  else if (r ~ /^lineNumber>/) ln = after_gt(r)
  else if (r ~ /^description>/) ds = after_gt(r)
  else if (r ~ /^\/mutation>/) {
    inm = 0
    if (!det) surv[++ns] = mc ":" ln " " pst " - " ds
  }
  next
}

# ------------------------------------------------------- line-based modes
{ lineno++; line = $0; sub(/\r$/, "", line) }

lineno == 1 && line == "---" { fm = 1; next }
fm == 1 {
  if (line == "---") { fm = 2; next }
  k = line; sub(/:.*/, "", k); v = line; sub(/^[^:]*:/, "", v)
  front[trim(k)] = trim(v)
  next
}

/^## / { section = trim(substr(line, 4)); seen[section] = 1; next }
/^# / && title == "" { title = trim(substr(line, 3)); next }

mode == "task" || mode == "acs" {
  if (line ~ /^- AC-[0-9]+:/) {
    id = line; sub(/^- /, "", id); sub(/:.*/, "", id)
    text = line; sub(/^- AC-[0-9]+:/, "", text)
    if (id in acseen) err("line " lineno ": " id " is listed twice")
    acseen[id] = 1; acs[++nacs] = id
    if (trim(text) == "") err("line " lineno ": " id " has no text")
  }
  next
}

mode == "plan" || mode == "rows" || mode == "files" {
  if (section == "Files" && line ~ /^- /) {
    n = split(substr(line, 3), p, "·")
    path = cell(p[1]); act = cell(p[2])
    if (n < 3) { if (mode == "plan") err("line " lineno ": Files entry needs 'path · new|change|delete · why'"); next }
    if (act != "new" && act != "change" && act != "delete") { if (mode == "plan") err("line " lineno ": action must be new, change or delete, not '" act "'"); next }
    if (path ~ /\*/) { if (mode == "plan") err("line " lineno ": list exact paths, not patterns: " path); next }
    nfiles++
    if (mode == "files") print path "\t" act
    next
  }
  if (section == "Tests" && line ~ /^\|/) {
    if (line ~ /^\| *AC *\|/ || line ~ /^\|[- |]+\|$/) next
    n = split(line, c, "|")
    if (n != 7) { if (mode == "plan") err("line " lineno ": test rows need 5 columns: AC | Test class | Method | Kind | Expect"); next }
    ac = cell(c[2]); cls = cell(c[3]); m = cell(c[4]); kind = cell(c[5]); ex = cell(c[6])
    if (mode == "rows") { print ac "\t" cls "\t" m "\t" kind "\t" ex; next }
    nrows++
    if (!(ac in known)) err("line " lineno ": " ac " is not an acceptance criterion of the task")
    if (cls !~ /^[a-z_][a-zA-Z0-9_]*(\.[a-zA-Z_][a-zA-Z0-9_]*)*\.[A-Z][A-Za-z0-9_$]*$/) err("line " lineno ": test class must be fully qualified, like com.acme.order.OrderServiceTest: " cls)
    num = ac; sub(/^AC-/, "", num)
    if (m !~ ("^ac" num "_[A-Za-z0-9_]+$")) err("line " lineno ": method for " ac " must be named ac" num "_<behaviour>, not '" m "'")
    if (kind !~ /^(unit|slice|integration|architecture)$/) err("line " lineno ": kind must be unit, slice, integration or architecture, not '" kind "'")
    if (ex != "fail" && ex != "pass") err("line " lineno ": expect must be fail or pass, not '" ex "'")
    key = cls "#" m
    if (key in rowseen) err("line " lineno ": " key " is listed twice")
    rowseen[key] = 1
    covered[ac] = 1
    if (ex == "fail") newbehaviour[ac] = 1
    next
  }
  if (section == "Questions" && line ~ /^- /) {
    q = trim(substr(line, 3))
    if (q == "none") { qnone = 1; next }
    if (q !~ /^Q-[0-9]+: .+ · Default: .+/) { if (mode == "plan") err("line " lineno ": question must be 'Q-n: <closed question> · Default: <what happens without an answer>'"); next }
    nq++
    next
  }
  next
}

mode == "review" || mode == "human" || mode == "minor" || mode == "proofs" {
  if (section == "Findings" && line ~ /^- /) {
    f = trim(substr(line, 3))
    if (f == "none") next
    n = split(f, p, "·")
    if (n < 5 || cell(p[1]) !~ /^F-[0-9]+$/) { if (mode == "review") err("line " lineno ": finding must be 'F-n · blocker|major|minor · where · problem · fix'"); next }
    sev = cell(p[2])
    if (sev != "blocker" && sev != "major" && sev != "minor") { if (mode == "review") err("line " lineno ": severity must be blocker, major or minor, not '" sev "'"); next }
    if (sev == "minor") { nminor++; if (mode == "minor") print cell(p[3]) ": " cell(p[4]); next }
    nhard++
    if (kind == "code" || kind == "security") {
      pr = (n >= 6) ? cell(p[6]) : ""
      if (pr !~ /^proof: [a-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*\.[A-Z][A-Za-z0-9_]*ProofTest#[A-Za-z_][A-Za-z0-9_]*$/) {
        if (mode == "review") err("line " lineno ": " cell(p[1]) " is " sev " but has no proof. Add '· proof: com.acme.SomethingProofTest#method' (a failing test through the real API), make it minor, or drop it")
        next
      }
      sub(/^proof: /, "", pr); i = index(pr, "#")
      if (mode == "proofs") print cell(p[1]) "\t" substr(pr, 1, i - 1) "\t" substr(pr, i + 1)
    }
    next
  }
  if (section == "Questions" && line ~ /^- /) {
    q = trim(substr(line, 3)); if (q == "none") next
    if (q !~ /^Q-[0-9]+: .+ · Default: .+/) { if (mode == "review") err("line " lineno ": question must be 'Q-n: <closed question> · Default: <what happens without an answer>'"); next }
    nq++; next
  }
  if (section == "Needs human" && line ~ /^- /) {
    h = trim(substr(line, 3)); if (h == "none") next
    if ((kind == "code" || kind == "security") && h !~ /^(security|data loss|breaking change): /) {
      if (mode == "review") err("line " lineno ": 'Needs human' only takes 'security: ', 'data loss: ' or 'breaking change: ' items. Prove anything else with a test or drop it")
      next
    }
    nh++; if (mode == "human") print h
    next
  }
  next
}

END {
  if (mode == "junit") exit 0
  if (mode == "pit") {
    print "total " (total + 0); print "detected " (detected + 0)
    for (i = 1; i <= ns; i++) print "survived " surv[i]
    exit 0
  }
  if (mode == "acs") { for (i = 1; i <= nacs; i++) print acs[i]; exit 0 }
  if (mode == "rows" || mode == "files" || mode == "human" || mode == "minor" || mode == "proofs") exit 0

  if (mode == "task") {
    if (title == "") err("the first line must be '# <task id>: <title>'")
    if (!seen["Goal"]) err("missing section '## Goal'")
    if (!seen["Acceptance criteria"]) err("missing section '## Acceptance criteria'")
    if (nacs == 0) err("no acceptance criteria. Write them as '- AC-1: Given ..., when ..., then ...'")
    if (!bad) print "summary: " nacs " acceptance criteria"
  }

  if (mode == "plan") {
    if (front["deliverable"] != "task-plan") err("front matter must say 'deliverable: task-plan'")
    split("Approach Files Tests Risks Questions", need, " ")
    for (i = 1; i <= 5; i++) if (!seen[need[i]]) err("missing section '## " need[i] "'")
    if (nfiles == 0) err("the Files section lists no files")
    if (nrows == 0) err("the Tests section has no rows")
    for (i = 1; i <= nac; i++) {
      if (!(order[i] in covered)) err(order[i] " has no test")
      else if (!(order[i] in newbehaviour)) warn(order[i] " has only 'pass' tests: nothing new is tested for it")
    }
    if (!qnone && nq == 0) err("the Questions section must list questions or say '- none'")
    if (!bad) print "summary: " nfiles " files, " nrows " tests, " (nq + 0) " open questions"
  }

  if (mode == "review") {
    v = front["verdict"]
    if (v != "pass" && v != "revise" && v != "ask") err("front matter needs 'verdict: pass', 'verdict: revise' or 'verdict: ask'")
    if (!seen["Findings"]) err("missing section '## Findings'")
    if (!seen["Questions"]) err("missing section '## Questions'")
    if (!seen["Needs human"]) err("missing section '## Needs human'")
    if (v == "pass" && nhard > 0) err("verdict is pass but there are blocker or major findings")
    if (v == "revise" && nhard == 0) err("verdict is revise but there is no blocker or major finding")
    if (v == "ask" && nq == 0) err("verdict is ask but no question is listed")
    if (!bad) print "verdict: " v " (" (nhard + 0) " blocker/major, " (nminor + 0) " minor, " (nq + 0) " questions, " (nh + 0) " for a human)"
  }
  exit bad
}
