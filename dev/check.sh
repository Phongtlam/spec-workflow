#!/usr/bin/env bash
# Pre-commit checks for spec-workflow. Enforces the rules in CLAUDE.md that a
# script can verify, then runs dev/tests/hook.sh and dev/tests/skills.sh.
# Run from anywhere: dev/check.sh. CHECK_FAST=1 skips the claude CLI and dev/tests
# (used by dev/tests/mutations.sh, which tests this script).
set -u
unset $(git rev-parse --local-env-vars) # git hooks export GIT_DIR etc.; fixtures must never touch the real repo
cd "$(dirname "$0")/.." || exit 1

FAIL=0
fail() { echo "✘ $*"; FAIL=1; }
ok() { echo "✔ $*"; }

# 1. Manifests
if [ -z "${CHECK_FAST:-}" ] && command -v claude >/dev/null 2>&1; then
  claude plugin validate . >/dev/null 2>&1 && ok "marketplace.json valid" || fail "claude plugin validate . failed"
  claude plugin validate .claude-plugin/plugin.json >/dev/null 2>&1 && ok "plugin.json valid" || fail "claude plugin validate .claude-plugin/plugin.json failed"
else
  echo "- skipped manifest validation (claude CLI not used)"
fi
ruby -rjson -e 'p, m = ARGV.map { |f| JSON.parse(File.read(f)) }
  e = m["plugins"].find { |x| x["name"] == p["name"] }
  exit(p["name"] == "spec-workflow" && p["version"].is_a?(String) && m["name"] == "phongtlam" &&
       m["owner"].is_a?(Hash) && !e.nil? && e["source"] == "./")' \
  .claude-plugin/plugin.json .claude-plugin/marketplace.json 2>/dev/null \
  && ok "manifest fields" || fail "a .claude-plugin manifest is invalid"

# 2. Frontmatter parses as YAML, and skill names match their folders
if command -v ruby >/dev/null 2>&1; then
  OUT=$(LANG=en_US.UTF-8 ruby -Eutf-8 -ryaml -e '
    bad = 0
    (Dir["skills/*/SKILL.md"] + Dir["agents/*.md"]).sort.each do |f|
      begin
        y = YAML.load(File.read(f).split(/^---$/)[1])
        if f.start_with?("skills/") && y["name"] != File.basename(File.dirname(f))
          puts "#{f}: name \"#{y["name"]}\" does not match its folder"; bad = 1
        end
        %w[name description argument-hint].each do |k|
          next if k == "argument-hint" && !y.key?(k)
          (puts "#{f}: #{k} must be a string (quote it)"; bad = 1) unless y[k].is_a?(String)
        end
        if File.read(f).include?("Skill(\"") && y["allowed-tools"] && !y["allowed-tools"].split.include?("Skill")
          puts "#{f}: calls Skill() but allowed-tools does not list Skill"; bad = 1
        end
        (y["hooks"] || {}).each do |event, groups|
          (puts "#{f}: #{event} hook output never reaches the model"; bad = 1) unless event == "UserPromptSubmit"
          groups.flat_map { |g| g["hooks"] }.each do |h|
            ok = h["command"].scan("/scripts/plan-hook.sh").size == 2 && h["command"].end_with?("sh \"$S\"; true")
            (puts "#{f}: hook does not run scripts/plan-hook.sh"; bad = 1) unless ok
          end
        end
      rescue => e
        puts "#{f}: #{e.message}"; bad = 1
      end
    end
    exit bad')
  [ $? -eq 0 ] && ok "frontmatter YAML parses" || fail "frontmatter: $OUT"
else
  fail "ruby is needed for the frontmatter checks"
fi

# 3. Every skill is in the README skills table
for d in skills/*/; do
  s=$(basename "$d")
  sed '/^### Options/,$d' README.md | grep -q "^| \`$s\` |" || fail "skill '$s' missing from the README skills table"
done
ok "README skills table checked"

# 4. Every config variable is documented in README and handled by setup
for v in $(grep -rhoE 'SPEC_WORKFLOW_[A-Z_]+' skills scripts | sort -u); do
  grep -q "$v" README.md || fail "$v is used but not documented in README.md"
  grep -q "$v" skills/setup/SKILL.md || fail "$v is used but not handled in skills/setup/SKILL.md"
done
ok "config variables checked"

# 5. Every external plugin a skill calls is installed by setup and listed in README
for p in $( { grep -rhoE 'Skill\("[a-z0-9-]+:' skills | sed -E 's/Skill\("//; s/://';
              grep -rhoE 'claude plugin install [a-z0-9-]+' skills | awk '{print $4}'; } \
            | grep -v '^spec-workflow$' | sort -u); do
  grep -q "$p" skills/setup/SKILL.md || fail "plugin '$p' is used but setup does not install it"
  grep -q "$p" README.md || fail "plugin '$p' is used but README does not mention it"
done
ok "plugin dependencies checked"

# 5b. Every reference to this plugin's own skills and agent exists
for r in $(grep -rhoE 'spec-workflow:[a-z][a-z-]*' skills agents README.md | sort -u); do
  n=${r#spec-workflow:}
  [ -d "skills/$n" ] || [ -f "agents/$n.md" ] || fail "$r is referenced but does not exist"
done
ok "own skill and agent references checked"

# 6. No personal paths, old pointer, or old variable outside setup's migration step
HITS=$(grep -rnE '/Users/|phonglam|active-plan-path|OBSIDIAN_VAULT_PATH' skills agents scripts .claude-plugin \
       | grep -v '^skills/setup/SKILL.md:')
[ -z "$HITS" ] && ok "no personal paths or pointer usage" || fail "forbidden references:
$HITS"

# 6b. No shared state files in ~/.claude: they break parallel plans. Per-plan state goes in the plan folder.
STATE=$(grep -rnE '(~|\$HOME|CLAUDE_CONFIG_DIR[^/]*)/\.?claude\}?/' skills agents scripts \
        | grep -vE '\.claude\}?/(settings(\.local)?\.json|plugins/)' | grep -v '^skills/setup/SKILL.md:')
[ -z "$STATE" ] && ok "no shared state files under ~/.claude" || fail "shared state under ~/.claude (use the plan folder instead):
$STATE"

# 6c. Shared sections stay word-for-word the same across skills (CLAUDE.md design rules)
# section FILE START END: lines from the one starting with START up to (not including)
# the next one starting with END, "---" or "## ", trailing blank lines dropped.
section() {
  awk -v s="$2" -v e="$3" '
    on && (index($0, e) == 1 || index($0, "---") == 1 || index($0, "## ") == 1) { exit }
    index($0, s) == 1 { on = 1 }
    on { print }' "$1" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'
}
BAD=0
ROOT_REF=$(section skills/spec/SKILL.md "## Root Resolution" "---")
[ -n "$ROOT_REF" ] || { fail "Root Resolution not found in skills/spec/SKILL.md"; BAD=1; }
for f in $(ls skills/*/SKILL.md | grep -vE '^skills/(setup|run-qa)/'); do
  [ "$(section "$f" "## Root Resolution" "---")" = "$ROOT_REF" ] \
    || { fail "$f: Root Resolution differs from skills/spec/SKILL.md"; BAD=1; }
done
RAG_REF=$(section skills/spec/SKILL.md "Plan memory comes from" "Use it opportunistically")
[ -n "$RAG_REF" ] || { fail "Plan RAG Policy not found in skills/spec/SKILL.md"; BAD=1; }
for f in skills/decompose/SKILL.md skills/implement-plan/SKILL.md; do
  [ "$(section "$f" "Plan memory comes from" "Use it opportunistically")" = "$RAG_REF" ] \
    || { fail "$f: Plan RAG Policy differs from skills/spec/SKILL.md"; BAD=1; }
done
[ $BAD -eq 0 ] && ok "Root Resolution and Plan RAG Policy text consistent across skills"

# 7. Behaviour tests, in parallel
if [ -z "${CHECK_FAST:-}" ]; then
  T=$(mktemp -d)
  for t in hook skills; do (dev/tests/$t.sh > "$T/$t" 2>&1; echo $? > "$T/$t.rc") & done
  wait
  for t in hook skills; do
    N=$(grep -c '✔' "$T/$t")
    [ "$(cat "$T/$t.rc")" = 0 ] && ok "dev/tests/$t.sh: $N passed" || fail "dev/tests/$t.sh:
$(grep -v '✔' "$T/$t")"
  done
  rm -rf "$T"
fi

# 8. Version bumped when anything changed since origin/main (every PR bumps it)
if git rev-parse --verify -q origin/main >/dev/null; then
  if ! git diff --quiet origin/main \
     || [ -n "$(git status --porcelain -- skills agents scripts .claude-plugin)" ]; then
    OLD=$(git show origin/main:.claude-plugin/plugin.json | sed -nE 's/.*"version": *"([^"]+)".*/\1/p')
    NEW=$(sed -nE 's/.*"version": *"([^"]+)".*/\1/p' .claude-plugin/plugin.json)
    [ "$OLD" != "$NEW" ] && [ "$(printf '%s\n%s\n' "$OLD" "$NEW" | sort -V | tail -1)" = "$NEW" ] \
      && ok "version bumped ($OLD → $NEW)" \
      || fail "files changed but version $NEW is not newer than $OLD — bump it in .claude-plugin/plugin.json"
  else
    ok "no changes since origin/main"
  fi
elif [ -n "${CI:-}" ]; then
  fail "origin/main not found, so the version was not checked"
else
  echo "- skipped version check (no origin/main)"
fi

# 9. The current version has a changelog entry
V=$(sed -nE 's/.*"version": *"([^"]+)".*/\1/p' .claude-plugin/plugin.json)
grep -qxF "## $V" CHANGELOG.md && ok "changelog covers $V" || fail "CHANGELOG.md has no entry for $V"

echo
[ $FAIL -eq 0 ] && echo "All checks passed." || echo "Checks failed."
exit $FAIL
