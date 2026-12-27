---
name: plan-status
description: Show where a spec-workflow plan stands (current phase, progress, errors) for the current repo or any plan by name; --pause sets a plan aside.
argument-hint: "[plan-name] [--pause]"
user-invocable: true
allowed-tools: Read Edit Glob Bash AskUserQuestion Skill
---

# Plan Status — Check Planning Progress

**Plan root:** `${PLAN_ROOT}` (from the `SPEC_WORKFLOW_ROOT` environment variable — required, see Root Resolution)
**Plans folder:** `${PLANS_DIR}` (= `${PLAN_ROOT}/plans`)

You are checking the status of plans stored in the plan root. This skill is read-only, except for `--pause` (see Pausing a Plan).

## Root Resolution

Every plan lives under one root folder, set by the `SPEC_WORKFLOW_ROOT` environment variable. Any directory works: a plain folder, a synced folder, or an Obsidian vault. Plans go in `${PLANS_DIR}` (= `${PLAN_ROOT}/plans`).

At the start of the skill, run `echo "$SPEC_WORKFLOW_ROOT"`.

- **Set:** use it as `PLAN_ROOT`. If that directory does not exist, stop with: "`SPEC_WORKFLOW_ROOT` points to `{path}`, which does not exist. Create it, or fix the value in the `env` block of `~/.claude/settings.json`." Create `${PLANS_DIR}` if it is missing.
- **Unset:** the root is required. Never fall back to a default, the working directory, or the repo. Invoke `Skill("spec-workflow:setup")`, which asks for a folder, creates it, and saves it to settings. Continue with the `SPEC_WORKFLOW_ROOT=` path it reports. If the user cancels setup, stop with: "spec-workflow needs a plan root folder. Run `/spec-workflow:setup` when ready."

---

## Steps

1. **Pick the plan to show.** Several plans can be open at once, so there is no single active plan.
   - If `$ARGUMENTS` names a plan, match it against folder slugs in `${PLANS_DIR}` (case-insensitive; an exact match wins, else partial match OK). One match → step 3. Several → AskUserQuestion to pick. If the match has no `task_plan.md`, show it as spec only: its spec status and the next command (`/spec-workflow:spec {slug}` for a draft, `/spec-workflow:decompose --plan {slug}` when approved), then stop.
   - Otherwise get the current repo (`git rev-parse --show-toplevel`, else the working directory) and find plans whose `task_plan.md` frontmatter has `repo:` or `workspace:` equal to it and `status` other than `completed` or `paused`. One match → step 3. Several → AskUserQuestion to pick one, listing name, author, status and updated date.
   - No match → step 2.

2. **List all plans.** Glob `${PLANS_DIR}/*/task_plan.md`. For each, read the first 15 lines to extract plan name, author, status, repo and updated date. Show the author next to each plan name (`unknown` when the field is missing or empty). Sort by updated date (newest first).

   Also glob `${PLANS_DIR}/*/spec.md` for folders without a `task_plan.md` and list them as `spec only`, with the next command from step 1.

   If there are no plans at all, say "No plans found. Use /spec-workflow:spec to create one." and stop.

   If there are multiple plans, use AskUserQuestion to let the user pick one to view in detail. It takes 2-4 options, so offer the most recent ones; the user can type any other name from the list.

3. **Show plan status.** Read the plan's task_plan.md fully. Count total phases (`### Phase` headings), completed phases (`**Status:** complete`), and in-progress phases (`**Status:** in_progress`). Also count error table rows.

   Display a compact summary:

   ```
   Plan: {plan name}
   Author: {author, or "unknown"}
   Repo: {repo path}{  (worktree: {workspace}) if set}
   Status: {status from frontmatter}
   Progress: Phase {current} of {total}   (or "All {total} phases complete")

     [x] Phase 1: {name}
     [x] Phase 2: {name}
     [>] Phase 3: {name}  <-- current
     [ ] Phase 4: {name}
     [ ] Phase 5: {name}

   Errors logged: {count}
   Last updated: {date from frontmatter}
   Plan directory: {absolute path}
   ```

   Use `[x]` for complete, `[>]` for in_progress, `[ ]` for pending.

   If other open plans exist for the same repo, add one line: `Also open in this repo: {name} ({author}), …`. If paused plans exist for the repo, add `Paused in this repo: {name}, …`.

4. **Offer next actions.** After showing status, mention available commands:
   - `/spec-workflow:implement-plan --plan {slug}` to keep building
   - `/spec-workflow:resume-plan {slug}` to load this plan's full context into the session
   - `/spec-workflow:spec` to create a new plan
   - `/spec-workflow:plan-status {slug} --pause` to set it aside (when it is not paused or completed)

## Pausing a Plan

With `--pause` in `$ARGUMENTS`, pick the plan as in step 1 (a plan name is matched against every plan, paused ones included), show its status (step 3), then:

1. If its `status` is `completed` or already `paused`, say so and stop.
2. Ask with AskUserQuestion: "Pause **{plan name}** ({author})? The plan hook stops loading it and skills no longer pick it by repo. `/spec-workflow:resume-plan {slug}` or `/spec-workflow:implement-plan --plan {slug}` makes it active again." Options: "Pause it", "Cancel".
3. On "Pause it", set `status: paused` and `updated: {today}` in task_plan.md frontmatter, and append to progress.md: `- {today}: plan paused via /spec-workflow:plan-status`. Change nothing else, and never touch another plan.

## Guidelines

- Without `--pause` this is a **read-only** skill — it never modifies plan files. With it, it changes only the chosen plan's `status`, after the user confirms.
- Keep output compact and scannable. This answers "where am I?" quickly.
- If a plan has no frontmatter (legacy plan), extract what you can from the markdown content (headings, phase statuses).
- Handle gracefully if plan files are missing (e.g., only task_plan.md exists, no progress.md).
- If the plan has `status: completed`, show it clearly so the user knows there's nothing to resume.
