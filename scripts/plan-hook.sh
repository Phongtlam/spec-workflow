#!/bin/sh
# Prints plan context for the UserPromptSubmit hook, the only event used here whose plain
# stdout reaches the model. Finds open plans whose task_plan.md `repo:` or `workspace:`
# frontmatter matches the current git repo, so several plans can run in parallel without a
# global pointer. Silent when nothing matches.

PLAN_ROOT="${SPEC_WORKFLOW_ROOT:-}"
[ -n "$PLAN_ROOT" ] && [ -d "$PLAN_ROOT/plans" ] || exit 0

REPO=$(git rev-parse --show-toplevel 2>/dev/null || pwd)

# field FILE NAMES: values of the frontmatter keys matching NAMES (a regex), one per line,
# without quotes, trailing comments, trailing slashes or CRs.
field() {
  tr -d '\r' < "$1" | sed -n '1{/^---$/!q;};2,/^---$/p' | sed -nE "s/^($2): *//p" | sed -E \
    -e 's/^"([^"]*)".*$/\1/;t end' \
    -e "s/^'([^']*)'.*\$/\\1/;t end" \
    -e 's/(^|[[:space:]]+)#.*$//' \
    -e ':end' \
    -e 's/[[:space:]]+$//' \
    -e 's#(.)/+$#\1#'
}

MATCHES=""
for f in "$PLAN_ROOT"/plans/*/task_plan.md; do
  [ -f "$f" ] || continue
  case "$(field "$f" status)" in completed|paused) continue ;; esac
  if field "$f" 'repo|workspace' | grep -qxF -- "$REPO"; then
    MATCHES="${MATCHES}$(dirname "$f")
"
  fi
done

COUNT=$(printf '%s' "$MATCHES" | grep -c .)
[ "$COUNT" -eq 0 ] && exit 0

if [ "$COUNT" -gt 1 ]; then
  echo "[spec-workflow] $COUNT open plans for $REPO:"
  printf '%s' "$MATCHES" | while IFS= read -r d; do
    AUTHOR=$(field "$d/task_plan.md" author)
    echo "  - $d${AUTHOR:+ (by $AUTHOR)}"
  done
  echo "[spec-workflow] Stay on the plan this session is working on; update only its files."
  exit 0
fi

PLAN_DIR=$(printf '%s' "$MATCHES" | head -1)
PLAN="$PLAN_DIR/task_plan.md"
AUTHOR=$(field "$PLAN" author)
PHASE=$(field "$PLAN" current_phase | head -1 | tr -dc '0-9')
PHASE=${PHASE:-1}

echo "[spec-workflow] Plan: $PLAN_DIR${AUTHOR:+ (by $AUTHOR)} — Phase $PHASE active"
# The current phase's section only: "### Phase 1:" but not "### Phase 10:", up to the next
# phase or "## " heading.
tr -d '\r' < "$PLAN" | awk -v n="$PHASE" '
  inside && /^## / { exit }
  /^### Phase / { if (inside) exit
                  num = $0; sub(/^### Phase /, "", num); sub(/[^0-9].*$/, "", num)
                  if (num == n) inside = 1 }
  inside' | head -25
echo ''
echo '=== recent progress ==='
tail -15 "$PLAN_DIR/progress.md" 2>/dev/null
echo ''
echo "[spec-workflow] Read findings.md for research context. Stay focused on Phase $PHASE. Log what you do in progress.md, and keep task_plan.md checkboxes and status current. Verify before marking complete."
exit 0
