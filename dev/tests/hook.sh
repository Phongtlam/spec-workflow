#!/usr/bin/env bash
# Fixture tests for scripts/plan-hook.sh, run under every POSIX shell available.
set -u
unset $(git rev-parse --local-env-vars) # git hooks export GIT_DIR etc.; fixtures must never touch the real repo
cd "$(dirname "$0")/../.." || exit 1
HOOK="$PWD/scripts/plan-hook.sh"
FAIL=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/root/plans/demo" "$T/my repo/sub" "$T/plain" && git -C "$T/my repo" init -q
REPO=$(git -C "$T/my repo" rev-parse --show-toplevel)
PLAIN=$(cd "$T/plain" && pwd -P)

# plan FRONTMATTER_LINES: writes the demo plan
plan() {
  { printf -- '---\nplan: "demo"\n%b\n---\n## Phases\n' "$1"
    printf '### Phase 1: Build\n- [ ] first task\n- **Status:** in_progress\n'
    printf '### Phase 10: Later\n- [ ] later task\n- **Status:** pending\n## Errors\n- unrelated\n'
  } > "$T/root/plans/demo/task_plan.md"
}
hook() { (cd "$DIR" && SPEC_WORKFLOW_ROOT="${ROOT-$T/root}" "$SH" "$HOOK" 2>&1); }
report() { [ "$1" -eq 0 ] && echo "✔ hook ($SH): $2" || { echo "✘ hook ($SH): $2: $OUT"; FAIL=1; }; }
# expect NAME FRONTMATTER WANT [NOT]: output contains WANT (empty: no output at all) and not NOT
expect() {
  plan "$2"; OUT=$(hook)
  if [ -z "$3" ]; then [ -z "$OUT" ]; else
    printf '%s' "$OUT" | grep -qF -- "$3" && { [ -z "${4:-}" ] || ! printf '%s' "$OUT" | grep -qF -- "$4"; }
  fi
  report $? "$1"
}

A='status: active\ncurrent_phase: 1'
for SH in sh bash dash; do
  command -v "$SH" >/dev/null 2>&1 || continue
  DIR="$T/my repo"
  "$SH" -n "$HOOK"; OUT=""; report $? "syntax"
  expect "finds plan by repo"            "repo: $REPO\n$A" "plans/demo — Phase 1 active"
  expect "finds plan by workspace"       "repo: /other\nworkspace: $REPO\n$A" "Phase 1 active"
  expect "keeps Phase 1 from Phase 10"   "repo: $REPO\n$A" "first task" "later task"
  expect "stops at the next section"     "repo: $REPO\nstatus: active\ncurrent_phase: 10" "later task" "unrelated"
  expect "reads double quotes"           "repo: \"$REPO\"\n$A" "Phase 1 active"
  expect "reads quotes, comments, slash" "repo: '$REPO/' # main\nstatus: active\ncurrent_phase: 1 # of 4" "Phase 1 active"
  expect "reads CRLF files"              "repo: $REPO\r\n$A\r" "Phase 1 active"
  expect "defaults to Phase 1"           "repo: $REPO\nstatus: active" "Phase 1 active"
  expect "shows the author"              "repo: $REPO\nauthor: \"O'Brien\"\n$A" "(by O'Brien)"
  expect "skips paused plans"            "repo: $REPO\nstatus: 'paused'\ncurrent_phase: 1" ""
  expect "skips completed plans"         "repo: $REPO\nstatus: completed\ncurrent_phase: 1" ""
  expect "silent for other repos"        "repo: /other\n$A" ""
  expect "ignores an empty repo"         "repo: \"\"\n$A" ""
  echo "did step one" > "$T/root/plans/demo/progress.md"
  expect "shows recent progress"         "repo: $REPO\n$A" "did step one"
  DIR="$T/my repo/sub"
  expect "works from a subfolder"        "repo: $REPO\n$A" "Phase 1 active"
  DIR="$PLAIN"
  expect "works outside git"             "repo: $PLAIN\n$A" "Phase 1 active"
  DIR="$T/my repo"
  ROOT="" OUT=$(ROOT="" hook); [ -z "$OUT" ]; report $? "silent when the root is unset"
  ROOT="$T/gone"; OUT=$(hook); [ -z "$OUT" ]; report $? "silent when the root is missing"; unset ROOT
  plan "repo: $REPO\n$A"; cp -R "$T/root/plans/demo" "$T/root/plans/demo2"
  OUT=$(hook); printf '%s' "$OUT" | grep -q "2 open plans"; report $? "lists several plans"
  rm -rf "$T/root/plans/demo2"
done
exit $FAIL
