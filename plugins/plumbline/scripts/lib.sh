# plumbline — helpers shared by plumbline.sh and task.sh. Sourced, not run.
# POSIX sh + awk + git. A PR CLI (gh or az) is optional.

# ---------------------------------------------------------- branch prefix

# Prefix for every branch plumbline creates. Repos with branch policies set
# it with: git config plumbline.branchPrefix feature/
branch_prefix() {
  _bp=$(git config --get plumbline.branchPrefix 2>/dev/null)
  printf '%s\n' "${_bp:-plumbline/}"
}

# -------------------------------------------------- foreign working-tree files
#
# Tooling (session hooks, team kits) can keep files modified or untracked in
# the working tree. `begin` records them with their content hash instead of
# refusing to start; later checks and commits ignore a recorded path as long
# as its content is unchanged. A recorded file that changes after `begin`
# counts as the step's own edit again.
#
# The snapshot lives in the git dir, so it is never committed:
#   $(git rev-parse --git-dir)/plumbline/<branch>.pre   lines: <hash|deleted> <tab> <path>

snap_file() { # snap_file [branch]
  _sb=${1:-$(git rev-parse --abbrev-ref HEAD 2>/dev/null)}
  printf '%s/plumbline/%s.pre\n' "$(git rev-parse --git-dir)" "$_sb"
}

snap_record() { # stdin: paths; stdout: <hash|deleted> <tab> <path>
  _in=$(mktemp); _ex=$(mktemp)
  cat > "$_in"
  while IFS= read -r _p; do
    [ -n "$_p" ] || continue
    if [ -f "$_p" ] || [ -L "$_p" ]; then printf '%s\n' "$_p" >> "$_ex"
    else printf 'deleted\t%s\n' "$_p"; fi
  done < "$_in"
  # one git call for all existing files
  [ -s "$_ex" ] && git hash-object --stdin-paths < "$_ex" | paste - "$_ex"
  rm -f "$_in" "$_ex"
}

snap_take() { # snap_take <branch>; stdin: the foreign paths to record. Prints how many.
  _sf=$(snap_file "$1")
  mkdir -p "$(dirname "$_sf")"
  snap_record > "$_sf"
  wc -l < "$_sf" | tr -d ' '
}

# Paths on stdin that are not carried-over foreign files: not in the snapshot,
# or changed since it was taken. Without a snapshot, every path passes.
snap_filter() { # snap_filter [branch]
  _sf=$(snap_file "${1:-}")
  if [ ! -s "$_sf" ]; then cat; return; fi
  snap_record | awk -F'\t' -v s="$_sf" '
    BEGIN { while ((getline l < s) > 0) { i = index(l, "\t"); h[substr(l, i + 1)] = substr(l, 1, i - 1) } }
    !($2 in h) || h[$2] != $1 { print $2 }'
}

# Refresh the hashes of paths already in the snapshot (for example when a
# session hook rewrote them before a resumed run). New paths are not added.
snap_refresh() { # snap_refresh [branch]
  _sf=$(snap_file "${1:-}")
  [ -s "$_sf" ] || return 0
  cut -f2 "$_sf" | snap_record > "$_sf.tmp" && mv "$_sf.tmp" "$_sf"
}

# ------------------------------------------------------------ pull requests

# pr_open <base-branch> <head-branch> <title> <body-file> [draft] [label]
# Opens a PR with the CLI that fits origin: gh for github.com, az for Azure
# DevOps. Prints the result. Returns 1 (never exits) when no PR was opened, so
# the caller can tell the user to open it by hand and carry on.
pr_open() {
  _base=$1; _head=$2; _title=$3; _body=$4; _draft=${5:-}; _label=${6:-}
  _url=$(git remote get-url origin 2>/dev/null)
  case "$_url" in
    *github.com[:/]*) _pr_gh ;;
    *dev.azure.com[:/]*|*.visualstudio.com[:/]*|*ssh.dev.azure.com*) _pr_az ;;
    *) printf 'no PR CLI for this remote (%s): open the PR by hand for branch %s.\n' "$_url" "$_head"; return 1 ;;
  esac
}

_pr_gh() {
  if ! command -v gh >/dev/null 2>&1; then
    printf 'gh is not installed: open the PR by hand for branch %s.\n' "$_head"; return 1
  fi
  set -- --base "$_base" --head "$_head" --title "$_title" --body-file "$_body"
  [ -n "$_draft" ] && set -- "$@" --draft
  if [ -n "$_label" ]; then
    gh label create "$_label" --force >/dev/null 2>&1 || true
    set -- "$@" --label "$_label"
  fi
  if _out=$(gh pr create "$@" 2>&1); then
    printf 'pull request: %s\n' "$_out"; return 0
  fi
  printf 'the PR could not be opened: %s\nOpen it by hand for branch %s.\n' "$_out" "$_head"; return 1
}

# Azure DevOps rejects descriptions over 4000 characters.
_pr_az_body() {
  awk 'BEGIN { max = 3800 }
    { n += length($0) + 1
      if (n > max) { cut = 1; exit }
      print }
    END { if (cut) { print ""; print "(Description shortened: Azure DevOps allows 4000 characters. The full text is in the branch.)" } }' "$_body"
}

_pr_az() {
  if ! command -v az >/dev/null 2>&1; then
    printf 'az is not installed: open the PR by hand for branch %s.\n' "$_head"; return 1
  fi
  _desc=$(_pr_az_body)
  # One argument holding the whole text: az joins description values with
  # newlines, and a single value keeps its own line breaks.
  set -- repos pr create --source-branch "$_head" --target-branch "$_base" \
    --title "$_title" --description "$_desc" --detect true \
    --output tsv --query '[pullRequestId, repository.webUrl]'
  [ -n "$_draft" ] && set -- "$@" --draft true
  [ -n "$_label" ] && set -- "$@" --labels "$_label"
  if ! _out=$(az "$@" 2>&1); then
    printf 'the PR could not be opened: %s\nOpen it by hand for branch %s.\n' "$_out" "$_head"; return 1
  fi
  _id=$(printf '%s\n' "$_out" | awk -F'\t' 'NF >= 1 && $1 ~ /^[0-9]+$/ { print $1; exit }')
  _web=$(printf '%s\n' "$_out" | awk -F'\t' 'NF >= 2 && $1 ~ /^[0-9]+$/ { print $2; exit }')
  if [ -z "$_id" ]; then
    printf 'az did not return a PR id: %s\nCheck the PR for branch %s by hand.\n' "$_out" "$_head"; return 1
  fi
  if [ -n "$_web" ]; then printf 'pull request: %s/pullrequest/%s\n' "$_web" "$_id"
  else printf 'pull request: #%s\n' "$_id"; fi
  # Check the description kept its line breaks.
  _back=$(az repos pr show --id "$_id" --detect true --query description -o tsv 2>/dev/null) || return 0
  _want=$(printf '%s\n' "$_desc" | wc -l | tr -d ' ')
  _got=$(printf '%s\n' "$_back" | wc -l | tr -d ' ')
  [ "$_got" -ge "$_want" ] || printf 'warning: the PR description came back with %s of %s lines; check it in Azure DevOps.\n' "$_got" "$_want"
  return 0
}
