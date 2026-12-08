# plumbline task track: format checks and report parsers. One awk program,
# selected with -v mode=...
#
#   task        check docs/tasks/<id>/task.md
#   acs         print the task's AC ids, one per line
#   plan        check plan.md (needs PL_ACS: the task's AC ids)
#   rows        print the plan's test rows: AC <tab> class <tab> method <tab> kind <tab> expect
#   files       print the plan's file list: path <tab> action
#   junit       parse JUnit XML reports: class <tab> name <tab> pass|fail|skip|broken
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
# A test that could not start is "broken", not a real failure: the Spring
# context did not load, Docker is missing, or a class is not there. Such an
# error must never count as "the test fails before the code exists" or as
# proof of a review finding.
mode == "junit" {
  r = $0
  if (r ~ /^testcase[ \t\r\n]/) {
    cls = attr(r, "classname"); name = attr(r, "name"); st = "pass"; open = 1; infail = 0
    if (name == "initializationError" || name == "classMethod") st = "broken"
    if (r ~ /\/>[ \t\r\n]*$/) { print cls "\t" name "\t" st; open = 0 }
    next
  }
  if (!open) next
  if (r ~ /^(failure|error)[ \t\r\n>\/]/) { if (st != "broken") st = "fail"; infail = 1 }
  else if (r ~ /^\/(failure|error)/) infail = 0
  else if (r ~ /^skipped[ \t\r\n>\/]/ && st == "pass") st = "skip"
  else if (r ~ /^\/testcase/) { print cls "\t" name "\t" st; open = 0; infail = 0; next }
  if (infail && r ~ /Failed to load ApplicationContext|ApplicationContext failure threshold|ContainerLaunchException|ContainerFetchException|Could not find a valid Docker environment|UnsatisfiedDependencyException|NoSuchBeanDefinitionException|BeanCreationException|BeanDefinitionStoreException|ExceptionInInitializerError|NoClassDefFoundError|ClassNotFoundException|NoSuchMethodError/) st = "broken"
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

END {
  if (mode == "junit") exit 0
  if (mode == "pit") {
    print "total " (total + 0); print "detected " (detected + 0)
    for (i = 1; i <= ns; i++) print "survived " surv[i]
    exit 0
  }
  if (mode == "acs") { for (i = 1; i <= nacs; i++) print acs[i]; exit 0 }
  if (mode == "rows" || mode == "files") exit 0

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


  exit bad
}
