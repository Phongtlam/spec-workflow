#!/usr/bin/env bash
# Tests dev/check.sh itself: breaks a copy of the repo in one way at a time and requires the
# check to fail with the expected message. Copies run in parallel.
set -u
unset $(git rev-parse --local-env-vars) # git hooks export GIT_DIR etc.; fixtures must never touch the real repo
cd "$(dirname "$0")/../.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
JOBS=0
edit() { sed "$1" "$2" > "$2.new" && mv "$2.new" "$2"; }  # portable sed -i
# m NAME EXPECTED_MESSAGE COMMAND
m() {
  (
    C="$T/$1"; mkdir -p "$C"; git ls-files -co --exclude-standard | grep -vE '^(\.agents|\.claude)/|^skills-lock' | tar cf - -T - | tar xf - -C "$C"
    cd "$C" || exit
    git init -q . && git add -A && git -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm base
    git update-ref refs/remotes/origin/main HEAD
    BEFORE=$(git status --porcelain); eval "$3"
    if [ "$1" != none ] && [ "$(git status --porcelain)" = "$BEFORE" ]; then echo "✘ mutation $1 changed nothing" > "$T/$1.out"; exit; fi
    OUT=$(CHECK_FAST=1 dev/check.sh 2>&1); R=$?
    if [ "$1" = none ]; then [ $R -eq 0 ]; else [ $R -ne 0 ] && printf '%s' "$OUT" | grep '✘' | grep -qF -- "$2"; fi \
      && echo "✔ mutation: $1" > "$T/$1.out" || printf '✘ mutation %s not caught:\n%s\n' "$1" "$OUT" > "$T/$1.out"
  ) &
  JOBS=$((JOBS + 1)); [ $((JOBS % 6)) -eq 0 ] && wait
}
m none             "" ":"
m manifest-name    "manifest is invalid" "edit '/^  \"name\"/d' .claude-plugin/plugin.json"
m market-source    "manifest is invalid" "edit 's#\"source\": \"./\"#\"source\": \"./nope\"#' .claude-plugin/marketplace.json"
m hook-path        "does not run scripts/plan-hook.sh" "edit 's/plan-hook.sh/plan-hoook.sh/' skills/resume-plan/SKILL.md"
m hook-event       "never reaches the model" "edit 's/^  UserPromptSubmit:/  Stop:/' skills/resume-plan/SKILL.md"
m hint-list        "argument-hint must be a string" "edit 's/^argument-hint: .*/argument-hint: [x]/' skills/plan-status/SKILL.md"
m agent-name       "name must be a string" "edit '/^name:/d' agents/build-agent.md"
m skill-folder     "does not match its folder" "edit 's/^name: spec\$/name: specs/' skills/spec/SKILL.md"
m skill-tool       "does not list Skill" "edit '/^allowed-tools/s/ Skill//' skills/spec/SKILL.md"
m readme-row       "missing from the README skills table" "edit '/^| .run-qa. | Optional/d' README.md"
m config-var       "SPEC_WORKFLOW_NEW is used but not" "echo 'SPEC_WORKFLOW_NEW' >> skills/spec/SKILL.md"
m plugin-dep       "'other-plugin' is used but setup" "echo 'Skill(\"other-plugin:x\")' >> skills/run-qa/SKILL.md"
m own-reference    "is referenced but does not exist" "echo '/spec-workflow:nope' >> skills/spec/SKILL.md"
m personal-path    "forbidden references" "echo '/Users/someone/x' >> skills/spec/SKILL.md"
m shared-state     "shared state under" "echo '\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}/plan.json' >> skills/spec/SKILL.md"
m root-text-gone   "Root Resolution differs" "edit 's/^## Root Resolution/## Root/' skills/decompose/SKILL.md"
m rag-text-drift   "Plan RAG Policy differs" "edit 's/A failed RAG call never blocks/A failed call never blocks/' skills/decompose/SKILL.md"
m no-bump          "is not newer than" "echo x >> README.md"
m downgrade        "is not newer than" "edit 's/\"version\": \"[^\"]*\"/\"version\": \"0.0.1\"/' .claude-plugin/plugin.json"
m changelog        "CHANGELOG.md has no entry" "edit 's/\"version\": \"[^\"]*\"/\"version\": \"99.0.0\"/' .claude-plugin/plugin.json"
wait
cat "$T"/*.out
[ "$(cat "$T"/*.out | grep -c '^✔')" -eq "$JOBS" ] || { echo "✘ not every mutation passed ($JOBS started)"; exit 1; }
