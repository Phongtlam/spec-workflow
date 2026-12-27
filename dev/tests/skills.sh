#!/usr/bin/env bash
# Runs the shell that the skills ship. Snippets are read out of the markdown, so these
# tests break when the shipped text does. {placeholders} are filled with fixture paths.
set -u
unset $(git rev-parse --local-env-vars) # git hooks export GIT_DIR etc.; fixtures must never touch the real repo
cd "$(dirname "$0")/../.." || exit 1
ROOT_DIR=$PWD
FAIL=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
check() { [ "$1" -eq 0 ] && echo "✔ skills: $2" || { echo "✘ skills: $2"; FAIL=1; }; }
# block FILE HEADING: the first ```bash block after the line that starts with HEADING
block() {
  awk -v h="$2" 'index($0, h) == 1 { on = 1; next }
    on && /^```bash$/ { code = 1; next }
    code && /^```$/ { exit }
    code { print }' "$1"
}
IP=skills/implement-plan/SKILL.md

# 1. Hook commands from the frontmatter: plugin root, cache fallback, unset root
mkdir -p "$T/root/plans/x" "$T/cfg dir/plugins/cache/p/spec-workflow"
REPO=$(git rev-parse --show-toplevel)
printf -- '---\nrepo: %s\nstatus: active\ncurrent_phase: 1\n---\n### Phase 1: A\n' "$REPO" > "$T/root/plans/x/task_plan.md"
for v in 0.12.0 0.9.0; do  # 0.9.0 last, so it has the newest timestamp
  mkdir -p "$T/cfg dir/plugins/cache/p/spec-workflow/$v/scripts"
  echo "echo version $v" > "$T/cfg dir/plugins/cache/p/spec-workflow/$v/scripts/plan-hook.sh"
done
for s in implement-plan resume-plan; do
  CMD=$(ruby -Eutf-8 -ryaml -e 'puts YAML.load(File.read(ARGV[0]).split(/^---$/)[1])["hooks"]["UserPromptSubmit"][0]["hooks"][0]["command"]' skills/$s/SKILL.md)
  CLAUDE_PLUGIN_ROOT="$ROOT_DIR" SPEC_WORKFLOW_ROOT="$T/root" sh -c "$CMD" | grep -q "Phase 1 active"
  check $? "$s hook runs from the plugin root"
  OUT=$(env -u CLAUDE_PLUGIN_ROOT CLAUDE_CONFIG_DIR="$T/cfg dir" sh -c "$CMD")
  [ "$OUT" = "version 0.12.0" ]; check $? "$s hook falls back to the newest cached version"
  OUT=$(env -u CLAUDE_PLUGIN_ROOT CLAUDE_CONFIG_DIR="$T/none" sh -c "$CMD" 2>&1); [ $? -eq 0 ] && [ -z "$OUT" ]
  check $? "$s hook is silent when no script is found"
done

# 2. The phase form decompose prescribes is the one the hook reads
P="$T/form"; mkdir -p "$P/plans/x" 
{ printf -- '---\nrepo: %s\nstatus: active\ncurrent_phase: 1\n---\n## Phases\n' "$REPO"
  sed -n 's/^> //p' skills/decompose/SKILL.md | awk '/^```$/ { if (on) exit; on = 1; next } on' \
    | sed 's/Phase N: {name}/Phase 1: Demo/; s/{task}/demo task/'
} > "$P/plans/x/task_plan.md"
SPEC_WORKFLOW_ROOT="$P" sh scripts/plan-hook.sh | grep -q '^- \[ \] demo task'
check $? "decompose's phase form is readable by the hook"

# 3. Wake lock: start, restart and release, in a plan folder with a space
D="$T/plan dir"; mkdir -p "$D"
START=$(block $IP '### 0b.2. Keep the computer awake' | sed "s#{PLAN_DIR}#$D#")
STOP=$(block $IP '### Release wake lock' | sed "s#{PLAN_DIR}#$D#")
[ -n "$START" ] && [ -n "$STOP" ]; check $? "wake lock snippets found"
if command -v caffeinate >/dev/null 2>&1; then
  sh -c "$START"; P1=$(cat "$D/.caffeinate.pid")
  # $PPID of that sh is this script, so the lock must outlive the sh
  sleep 0.5; ps -p "$P1" -o comm= | grep -q caffeinate; check $? "wake lock starts"
  sh -c "$START"; P2=$(cat "$D/.caffeinate.pid"); sleep 0.5
  ! ps -p "$P1" >/dev/null && ps -p "$P2" >/dev/null; check $? "wake lock restart replaces the old one"
  sh -c "$STOP"; sleep 0.5; ! ps -p "$P2" >/dev/null && [ ! -f "$D/.caffeinate.pid" ]; check $? "wake lock is released"
  sh -c 'sh -c "$1"; sleep 0.5' _ "$START"; P3=$(cat "$D/.caffeinate.pid"); sleep 1
  ! ps -p "$P3" >/dev/null; check $? "wake lock ends with its session"; sh -c "$STOP"
else
  sh -c "$START" && [ ! -f "$D/.caffeinate.pid" ]; check $? "wake lock is skipped without caffeinate"
fi
echo $$ > "$D/.caffeinate.pid"; sh -c "$STOP"; [ ! -f "$D/.caffeinate.pid" ]
check $? "a reused PID that is not caffeinate is left alone"

# 4. Screenshot cleanup succeeds with and without screenshots
CLEAN=$(block $IP '### Cleanup' | sed "s#{repo}#$D#")
for sh in sh bash zsh; do
  command -v $sh >/dev/null 2>&1 || continue
  $sh -c "$CLEAN"; R=$?; touch "$D/impl-plan-screenshot-1.png" "$D/keep.png"; $sh -c "$CLEAN"
  [ $R -eq 0 ] && [ ! -f "$D/impl-plan-screenshot-1.png" ] && [ -f "$D/keep.png" ]; check $? "screenshot cleanup ($sh)"
done

# 5. New-branch and worktree commands
git init -q "$T/app" && git -C "$T/app" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m init
fill() { sed "s#{repo-basename}#app#g; s#{repo}#$T/app#g; s#{plan-slug}#$1#g"; }
sh -c "$(block $IP '**New branch setup:**' | fill plan-a)" 2>/dev/null
[ "$(git -C "$T/app" branch --show-current)" = plan-a ]; check $? "new branch command"
WT=$(sh -c "$(block $IP '**Worktree setup:**' | fill plan-b)" 2>/dev/null | tail -1)
[ "$(git -C "$T/app-plan-b" branch --show-current)" = plan-b ]; check $? "worktree command"
mkdir -p "$T/w/plans/x"; printf -- '---\nrepo: %s\nworkspace: %s\nstatus: active\n---\n' "$T/app" "$WT" > "$T/w/plans/x/task_plan.md"
(cd "$T/app-plan-b" && SPEC_WORKFLOW_ROOT="$T/w" sh "$ROOT_DIR/scripts/plan-hook.sh") | grep -q "Phase 1 active"
check $? "the hook finds the plan from the worktree path that command prints"

# 6. run-qa's ralph-loop arguments reach the shell as five words, with the promise intact
ARGS=$(sed -nE 's/^Skill\("ralph-loop:ralph-loop", args="(.*)"\)$/\1/p' skills/run-qa/SKILL.md)
OUT=$(bash -c "set -- $ARGS; printf '%s\n' \"\$#\" \"\$2\" \"\$4\" \"\$5\"; printf '%s' \"\$1\" | grep -c '<promise>QA CLEAN</promise>'" 2>&1)
[ "$OUT" = "$(printf '5\n--max-iterations\n--completion-promise\nQA CLEAN\n1')" ]; check $? "run-qa loop arguments parse"

exit $FAIL
