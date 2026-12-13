---
name: audit-plans
description: "Audit spec-workflow plans after PRs merge: verify each against its default branch, write artifacts.md, mark completed and archive, with your confirmation."
user-invocable: true
allowed-tools: Write Edit Read Glob Grep Bash AskUserQuestion Agent Skill
---

# Audit Plans — Verify, Document, and Archive Plans

**Plan root:** `${PLAN_ROOT}` (from the `SPEC_WORKFLOW_ROOT` environment variable — required, see Root Resolution)
**Plans folder:** `${PLANS_DIR}` (= `${PLAN_ROOT}/plans`)
**Archive folder:** `${ARCHIVE_DIR}` (= `${PLAN_ROOT}/completed-plans`)

You are auditing all plans in the plan root. The goal is to find plans that are actually completed (PRs merged to their repo's default branch), confirm with the user, write delivery artifacts, and archive them.

## Root Resolution

Every plan lives under one root folder, set by the `SPEC_WORKFLOW_ROOT` environment variable. Any directory works: a plain folder, a synced folder, or an Obsidian vault. Plans go in `${PLANS_DIR}` (= `${PLAN_ROOT}/plans`).

At the start of the skill, run `echo "$SPEC_WORKFLOW_ROOT"`.

- **Set:** use it as `PLAN_ROOT`. If that directory does not exist, stop with: "`SPEC_WORKFLOW_ROOT` points to `{path}`, which does not exist. Create it, or fix the value in the `env` block of `~/.claude/settings.json`." Create `${PLANS_DIR}` if it is missing.
- **Unset:** the root is required. Never fall back to a default, the working directory, or the repo. Invoke `Skill("spec-workflow:setup")`, which asks for a folder, creates it, and saves it to settings. Continue with the `SPEC_WORKFLOW_ROOT=` path it reports. If the user cancels setup, stop with: "spec-workflow needs a plan root folder. Run `/spec-workflow:setup` when ready."

---

## GitHub CLI and Default Branch

This skill uses the GitHub CLI. If `gh auth status` fails, tell the user to install and log in to `gh`, and fall back to `git log` evidence only.

"Default branch" below always means each repo's real default branch, never an assumed `main` or `master`. Detect it per repo, first that works:

1. `gh repo view --json defaultBranchRef -q .defaultBranchRef.name` (run in the repo)
2. `git -C {repo} symbolic-ref --short refs/remotes/origin/HEAD`, with `origin/` stripped
3. whichever of `main`, `master`, `develop` or `trunk` exists (`git -C {repo} rev-parse --verify -q {name}`)

## Step 1: Discover All Plans

1. Use Glob to find all `task_plan.md` files: `${PLANS_DIR}/*/task_plan.md`
2. If none found, tell the user "No plans found." and stop.
3. Read the first 15 lines of each to extract:
   - `plan:` — plan name
   - `author:` — who created the plan (`unknown` if missing)
   - `status:` — current status (completed, active, paused, etc.)
   - `repo:` — primary repository path
   - `related_repos:` — additional repos (if present)
   - `updated:` — last updated date
   - `workspace:` — worktree path, if the plan used one
4. Also check if each plan folder already has an `artifacts.md` file (Glob: `{plan_folder}/artifacts.md`).
5. Glob `${PLANS_DIR}/*/spec.md` for folders with **no** `task_plan.md`. These are spec-only plans: read `plan:`, `author:`, `status:` and `updated:` from spec.md.

Categorize every plan into one of these buckets:
- **already-audited**: `status: completed` AND `artifacts.md` exists → skip entirely
- **needs-artifacts**: `status: completed` BUT no `artifacts.md` → needs PR lookup + artifacts file
- **audit-candidate**: any other status (`active`, `paused`, `in_progress`, or missing) → needs full audit
- **spec-only**: a spec.md with no task_plan.md. Never built, so there is no PR to find. List it as `stale spec` when `updated:` is more than 30 days ago, otherwise `spec in progress`. Report only: never archive, delete or change it. Suggest `/spec-workflow:decompose --plan {slug}` for an approved spec, or deleting the folder by hand if it is abandoned.

Several plans can be in progress at once, so there is no single active plan to skip. The audit protects in-progress work through evidence instead: a plan is only offered for completion when its PR is verified merged to the default branch, and every status change needs the user's confirmation. Plans still being built come back as `in progress` and are left untouched.

Present a summary table to the user:
```
| Plan | Author | Status | Has artifacts.md | Action |
|------|--------|--------|-------------------|--------|
| ... | ... | completed | Yes | Skip (already audited) |
| ... | ... | completed | No | Find PRs, write artifacts |
| ... | ... | active | — | Audit for completion |
| ... | ... | paused | — | Audit for completion |
| ... | ... | spec (draft) | — | Stale spec — review manually |
```

If there are no audit-candidates and no needs-artifacts plans, list any spec-only plans, then say "All plans are up to date. Nothing to audit." and stop.

## Step 2: Audit Candidates via Parallel Agents

For each **audit-candidate** plan, dispatch an Agent (model: sonnet) to verify whether it's actually completed. Group plans by repo when possible to reduce redundant git operations.

Each agent MUST:
1. Read the full `task_plan.md` to understand all phases and completion status
2. Check if the repo exists locally: `ls {repo_path}`
3. If repo exists, search for merged PRs:
   - `cd {repo_path} && gh pr list --state merged --search "{search_terms}" --limit 5 --json number,title,url,mergedAt,baseRefName,state`
   - Also: `git log --oneline -20 --all --grep="{keyword}"`
4. **CRITICAL: Verify the PR is on the default branch.** For each candidate PR:
   - `gh pr view {PR_NUMBER} --json mergedAt,baseRefName,state,mergeCommit`
   - OR: `git log {default branch} --oneline --grep="{PR_TITLE_OR_KEYWORD}" -5`
   - The PR must show `state: MERGED` AND `baseRefName` equal to the repo's default branch
5. Return a structured report:
   ```
   Plan: {name}
   Phases: {completed}/{total}
   PR: #{number} — {title}
   PR URL: {url}
   Merged: {date}
   Base branch: {default branch}
   Merge verified: {Yes — commit {hash} found on default branch / No — PR not merged}
   Key commits: {hash} {description}, ...
   Recommendation: {completed / in progress / paused / abandoned}
   Reasoning: {one line}
   ```

**Agent prompt template:**
```
Audit this spec-workflow plan to determine if it should be marked "completed".

Plan folder: {plan_folder_path}
Repo: {repo_path}
Default branch: {detected default branch, or "detect it" if unknown}
Related repos: {related_repos or "none"}

1. Read the full task_plan.md
2. Check if repo exists, search for merged PRs
3. If related_repos are listed, also search those repos for PRs related to this plan
4. VERIFY the PR landed on the default branch: run `gh pr view NNN --json mergedAt,baseRefName,state,mergeCommit` and confirm baseRefName is the default branch. If the default branch is unknown, detect it with `gh repo view --json defaultBranchRef -q .defaultBranchRef.name`, else `git symbolic-ref --short refs/remotes/origin/HEAD`
5. Check git log on default branch for the merge commit

Return a structured report with: plan name, phases total/completed, PR info (number, title, URL, merge date, base branch) for ALL repos, merge verification, key commits, recommendation (completed/in progress/paused/abandoned), one-line reasoning. Use "in progress" when phases are incomplete and there is recent work (commits or an open PR) but nothing merged to the default branch yet.
```

## Step 3: Find PRs for Needs-Artifacts Plans

For plans that are already `status: completed` but missing `artifacts.md`, also dispatch agents to find their PRs. Same verification requirements — confirm PRs are on the default branch.

If the plan already has a `## Delivery` section inline in task_plan.md, the agent should extract that data instead of searching git.

## Step 4: Present Findings and Confirm Completions

After all agents return, present the results to the user:

```
## Audit Results

| Plan | Phases | PR | Merged | Verified on main | Recommendation |
|------|--------|----|--------|-------------------|----------------|
| ... | 7/7 | #158 | 2026-04-13 | Yes | completed |
| ... | 2/5 | none | — | — | in progress |
```

For plans recommended as **completed** with verified merges, use AskUserQuestion (multiSelect) to confirm. This is the one confirmation for status changes: Steps 5 and 6 act only on the plans selected here and do not ask again.
- Question: "These plans have PRs verified merged to their default branch. Which ones should be marked completed?"
- Options: one per plan, labeled as `{plan name} ({author}) — PR #{number} merged to {branch} {date}`

Plans where the PR is NOT verified on the default branch: flag as "PR not on default branch — review manually" and do NOT include in the confirmation list.

Plans the user doesn't select stay as-is: no artifacts.md, no status change.

## Step 5: Write artifacts.md

For each confirmed plan (from Step 4) and each needs-artifacts plan (from Step 3):

Create `artifacts.md` in the plan folder:

```markdown
---
plan: "{plan name}"
author: "{author from task_plan.md, or empty}"
type: artifacts
created: {today's date YYYY-MM-DD}
tags:
  - plan
  - artifacts
---

# Delivery Artifacts

| Item | Details |
|------|---------|
| PR | [#{number} — {title}]({url}) |
| Merged | {YYYY-MM-DD} |
| Base branch | {default branch} |
| Merge verified | Yes — commit {hash} found on default branch |
| Key commits | `{hash}` {description} |
| | `{hash}` {description} |
```

If the plan has multiple PRs, list them all in the table.

**Migration:** If the plan's task_plan.md already contains a `## Delivery` section:
1. Extract the data from it into the new artifacts.md
2. Remove the `## Delivery` section from task_plan.md (use Edit to delete it)

## Step 6: Update Plan Statuses

For each plan the user selected in Step 4 (and no others):
- Read task_plan.md
- Update frontmatter: `status: completed` and `updated: {today}`

Plans where the merge was NOT verified were never offered; list them as "Skipped — PR not verified on default branch. Review manually."

## Step 7: Archive Completed Plans

After all artifacts are written and statuses updated:

1. Collect ALL plans now marked `status: completed` (both newly confirmed and previously completed).
2. **Leftover worktrees.** For each of these plans with a `workspace:` path that still exists and differs from `repo:`, check it with `git -C {workspace} status --porcelain`. Ask once with AskUserQuestion (multiSelect), listing only the clean ones: "Remove these worktrees? Their branches are merged." On yes, run `git -C {repo} worktree remove {workspace}` for each selected one; never pass `--force` and never delete the branch. List worktrees with uncommitted changes as "kept — has uncommitted changes". Also delete a leftover `{plan_folder}/.caffeinate.pid`.
3. Present the list and use AskUserQuestion: "Move these completed plans to `${ARCHIVE_DIR}/`?"
   - Options: "Yes, move all", "Let me pick which ones", "No, keep them in plans/"
4. If "Let me pick": use AskUserQuestion with multiSelect listing each plan.
5. If confirmed:
   - `mkdir -p "${ARCHIVE_DIR}"`
   - `mv "{plan_folder}" "${ARCHIVE_DIR}/{folder_name}"`
6. Archived plans stay part of plan memory: their spec, findings and lessons are what later plans learn from. If `SPEC_WORKFLOW_RAG` is not `none` and that server is connected with a `refresh_index` tool, call it once so the moved paths are indexed. A failure is reported, never fatal. Remind the user that their plan memory server must index `${ARCHIVE_DIR}` as well as `${PLANS_DIR}` (see the README's plan memory API).
7. Report what was moved and which worktrees were removed.

## Edge Cases

- **Repo doesn't exist locally**: Note "repo unavailable — unable to verify merge" in artifacts. Still allow user to confirm completion manually if they know the work is done.
- **No PRs found**: Search `git log` for relevant commits. If found, use commit info in artifacts. If nothing found, note "No PR or commits found" and recommend "paused" or "abandoned".
- **Plan has `## Delivery` inline in task_plan.md**: Extract to artifacts.md, remove from task_plan.md.
- **Plan still being built** (incomplete phases, recent commits, nothing merged): recommend `in progress`, write nothing, change nothing.
- **All plans already audited**: "All plans are up to date. Nothing to audit." Stop.
- **PR exists but NOT merged to the default branch** (e.g., merged to a feature branch, or still open): Flag clearly — do NOT recommend as completed.
- **Multiple PRs for one plan**: Include all in artifacts.md table.
- **Default branch can't be detected** by any method in "GitHub CLI and Default Branch": report "default branch unknown — unable to verify merge" and do not recommend completed.
- **Spec-only plan**: report it, change nothing (see Step 1).

## Guidelines

- Always verify against the actual default branch — never trust plan status alone.
- User confirmation is required at three points, each asked once: (1) which plans to mark completed (Step 4), (2) which worktrees to remove (Step 7), (3) which plans to archive (Step 7).
- Keep agent prompts focused — one clear task per agent, structured output format.
- Use sonnet model for agents to balance speed and cost.
- Absolute paths everywhere — no relative paths.
- Today's date for all timestamps: use the current date at runtime.
