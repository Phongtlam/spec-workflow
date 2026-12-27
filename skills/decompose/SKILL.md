---
name: decompose
description: Read an approved spec from the plan root folder and decompose it into implementation phases via planning-with-files. Creates task_plan.md and progress.md. Requires /spec-workflow:spec to have been run first.
argument-hint: "[--plan <plan_name>]"
user-invocable: true
allowed-tools: Write Edit Read Glob Grep Bash AskUserQuestion Skill
---

# Decompose — Break Spec into Implementation Phases

**Plan root:** `${PLAN_ROOT}` (from the `SPEC_WORKFLOW_ROOT` environment variable — required, see Root Resolution)
**Plans folder:** `${PLANS_DIR}` (= `${PLAN_ROOT}/plans`)

Reads an approved spec and decomposes it into implementation phases using planning-with-files.


## Root Resolution

Every plan lives under one root folder, set by the `SPEC_WORKFLOW_ROOT` environment variable. Any directory works: a plain folder, a synced folder, or an Obsidian vault. Plans go in `${PLANS_DIR}` (= `${PLAN_ROOT}/plans`).

At the start of the skill, run `echo "$SPEC_WORKFLOW_ROOT"`.

- **Set:** use it as `PLAN_ROOT`. If that directory does not exist, stop with: "`SPEC_WORKFLOW_ROOT` points to `{path}`, which does not exist. Create it, or fix the value in the `env` block of `~/.claude/settings.json`." Create `${PLANS_DIR}` if it is missing.
- **Unset:** the root is required. Never fall back to a default, the working directory, or the repo. Invoke `Skill("spec-workflow:setup")`, which asks for a folder, creates it, and saves it to settings. Continue with the `SPEC_WORKFLOW_ROOT=` path it reports. If the user cancels setup, stop with: "spec-workflow needs a plan root folder. Run `/spec-workflow:setup` when ready."

---

## Plan RAG Policy

Plan memory comes from the MCP server named by `SPEC_WORKFLOW_RAG`. Run `echo "$SPEC_WORKFLOW_RAG"` once, call the result `{rag}`:

- **Unset:** `{rag}` is `obsidian-plan-rag`, the default.
- **`none`:** plan memory is off. Skip this policy and every plan RAG step below without logging anything.
- **Any other value:** that server name.

The server must provide the plan memory API documented in the README: `similar_plans` is required; `repo_memory`, `search_knowledge`, `get_plan_context`, `refresh_index` and `index_status` are optional. Its tools appear as `mcp__…{rag}__<tool>`. Read each tool's schema for its argument names, and skip any optional tool the server does not provide. Results cite `filePath`, `sourceLineStart` and `sourceLineEnd`.

- **`{rag}` is connected and has `similar_plans`:** use it as described below.
- **Default, not connected:** log "Plan RAG unavailable, skipping" and continue.
- **Set explicitly, but not connected or missing `similar_plans`:** tell the user once: "Plan RAG server `{rag}` (from `SPEC_WORKFLOW_RAG`) is not connected or does not provide `similar_plans`. Connect it, or run `/spec-workflow:setup` to choose another server or `none`." Log it and continue without plan memory. Never use a different server instead.

A failed RAG call never blocks the workflow: log it and continue.

Use it opportunistically after reading the approved spec and findings. Call `refresh_index` or `index_status` when freshness matters, then use `similar_plans` with the spec goal, repo, and domain keywords. For clearly relevant prior plans, call `get_plan_context` to inspect phase structure and acceptance criteria. If the server provides `search_knowledge`, use it for domain notes that could change phase order or risks.

Use retrieved context to improve decomposition shape, sequencing, risk handling, and verification ideas. Cite useful returned snippets in `progress.md` or decomposition notes with `{filePath}:{sourceLineStart}-{sourceLineEnd}`. Without plan memory, continue from local spec/findings only.

---

## Step 1: Resolve the Plan

Plans are independent: several can be open at once, in the same repo or different ones. There is no global active-plan pointer — never write one.

1. If `--plan <name>` was given, glob `${PLANS_DIR}/*/` and match the slug (case-insensitive; an exact match wins, else partial match OK).
2. Otherwise, get the current repo (`git rev-parse --show-toplevel`, else the working directory) and find open plans whose `spec.md` frontmatter has `repo:` equal to that path, or whose `task_plan.md` has `repo:` or `workspace:` equal to it. Prefer plans with no `task_plan.md` yet; if exactly one plan has none, use it without asking.
3. One match → use it. Several → AskUserQuestion listing them (plan name, author, status, updated date). None → stop with: "No plan found for this repo. Run `/spec-workflow:spec <plan-name>` to create a spec first, or pass `--plan <name>`."

A plan is **open** when it has no `task_plan.md` yet (spec stage), or its `task_plan.md` `status` is neither `completed` nor `paused`. `spec.md` status never means finished.

Once resolved, `{PLAN_DIR}` is this plan for the rest of the session. Name the plan in summaries so parallel sessions stay distinguishable.

---

## Step 2: Validate Spec

Read `{PLAN_DIR}/spec.md`.

- **If missing:** Stop with: "No spec found at `{PLAN_DIR}/spec.md`. Run `/spec-workflow:spec` to create and approve a spec."
- **If `status: draft`:** Stop with: "Spec is still in draft. Run `/spec-workflow:spec {slug}` and choose Continue to review and approve it, or edit `{PLAN_DIR}/spec.md` and set `status: approved` yourself."
- **If `status: approved`:** Continue.

Read `{PLAN_DIR}/findings.md` for context. If missing, warn but continue — findings are helpful but not required.

If plan RAG is available, retrieve prior decomposition memory now. Prefer completed plans with similar repo/domain. Do not paste large prior plans into the new task plan; borrow only phase patterns, missing risk checks, and verification ideas that fit the current approved spec.

---

## Step 3: Check for Existing Plan Files

If `{PLAN_DIR}/task_plan.md` already exists:
- Ask with AskUserQuestion: "A task plan already exists ({done}/{total} phases complete). Re-decompose (replaces the phases in task_plan.md; progress.md is kept), or resume the existing plan?"
- Re-decompose → continue to Step 4. Keep `workspace:` and `created:` from the old frontmatter, and the rows of `## Decisions Made` and `## Errors Encountered`. If the old plan was `completed`, rename an existing `artifacts.md` to `artifacts-{today}.md`: it describes the earlier delivery, and `/spec-workflow:audit-plans` must verify the new work. Do not rewrite progress.md. In Step 5, once the Step 4 check has passed, append `## Re-decomposed: {today}` with the phases that were already complete and the checked tasks of any unfinished phase, and tell the Step 6 hand-off which work is already built so it is not planned again.
- Resume → invoke `Skill("spec-workflow:resume-plan")` with the plan's slug and stop.

---

## Step 4: Load Templates

Check that `planning-with-files:plan` is in this session's skills. If it is not, stop before writing any file: "`/spec-workflow:decompose` needs the planning-with-files plugin. Run `/spec-workflow:setup` to install or enable it."

Load planning-with-files templates:

```bash
ls -t ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/cache/*/planning-with-files/*/skills/planning-with-files/templates/*.md
```

Read `task_plan.md` and `progress.md` templates — if several cached versions match, use the first (newest) copy of each. Strip HTML comments (`<!-- ... -->`). If the glob matches zero files, use these fallback headings:
- task_plan.md: frontmatter + `## Phases` with phases in the form shown in Step 6
- progress.md: frontmatter + `## Sessions` section

---

## Step 5: Create Plan Files

### Frontmatter

Get today's date via `date +%Y-%m-%d`. Copy `plan`, `author`, `repo`, and `related_repos` from spec.md frontmatter. If spec.md has no `author` (older plans), use `git config user.name`, falling back to `$USER`. Set `created` and `updated` to today; when re-decomposing, keep the old `created` and `workspace` (Step 3).

### task_plan.md

Prepend frontmatter (type: `task_plan`, status: `active`, current_phase: `1`, tags: `[plan, task-plan]`).

Use only the template's headings. Remove its example phases, its `## Current Phase` section (frontmatter `current_phase` is the only copy) and empty table rows: `/spec-workflow:implement-plan` would run a leftover example phase. Fill in `## Goal` from the spec's Objective.

Write to `{PLAN_DIR}/task_plan.md`.

### progress.md

Only if the file does not exist yet: remove the template's example entries, its `## 5-Question Reboot Check` section and its closing reminder lines, prepend frontmatter (type: `progress`, tags: `[plan, progress]`), and write to `{PLAN_DIR}/progress.md`.

---

## Step 6: Hand Off to Planning-with-Files

Invoke `Skill("planning-with-files:plan")` with this context:

> These instructions override the planning-with-files defaults. The planning files live only in `{PLAN_DIR}/`: create no file in the current directory, do not run session catch-up, and do not ask the user anything. When the phases are written, return to Step 6b of `/spec-workflow:decompose`.
>
> task_plan.md and progress.md already exist at `{PLAN_DIR}/`. Write phase decomposition INTO the existing task_plan.md — do not recreate the file or overwrite its frontmatter. Append to the existing progress.md. findings.md also already exists from /spec-workflow:spec — do not recreate or overwrite it.
>
> Write every phase in exactly this form, because the hooks and other skills parse it. Number phases from 1 with no gaps:
>
> ```
> ### Phase N: {name}
> - [ ] {task}
> - **Status:** pending
> ```
>
> **Before decomposing into phases**, read `{PLAN_DIR}/spec.md` for approved requirements, success criteria, and boundaries. Also read `{PLAN_DIR}/findings.md` for research context. Use the spec to inform phase planning:
> - **Success criteria** → acceptance criteria for phases
> - **Key decisions** → already locked in by `/spec-workflow:spec`; treat them as fixed constraints (except `TBD` rows, which are open questions)
> - **Boundaries** → scope constraints for all phases
> - **Any remaining open question or `TBD`**, deferred by the user or not → decide now with best judgment (consistent with spec boundaries and repo patterns). Record each as `Judgment call: {question} → {choice} ({rationale})` in the relevant phase notes and in progress.md. Do not create tasks that ask the user
> - **Dependencies** → phase gates or blockers
>
> `/spec-workflow:implement-plan` runs every phase unattended. Phases must be executable without user input — no "confirm with user", "get approval", or "decide X" tasks.

---

## Step 6b: Decomposition Quality Loop

Before Step 7, score `{PLAN_DIR}/task_plan.md` in a fresh pass, 0-2 per axis, and revise only the gaps found. Do not ask the user during the loop: when a scope or sequencing decision cannot be inferred from `spec.md`, `findings.md` or repo patterns, make the best-judgment call and log it in progress.md.

Rubric:

| Axis | Check |
|------|-------|
| Success coverage | Every success criterion from `spec.md` maps to at least one phase task or acceptance criterion. When re-decomposing, a criterion met by work listed under `## Re-decomposed` counts as covered. |
| Vertical slicing | Phases produce complete, testable increments instead of layer-only work. |
| Dependency order | Early phases unblock later work, and risky or uncertain work comes first. |
| Scope discipline | Boundaries from `spec.md` are reflected as constraints or "do not do" notes. |
| Verification | Each phase has practical acceptance criteria and likely verification commands or checks. |
| Handoff quality | `implement-plan` can build from the plan without rereading all source material or asking the user anything. |

If the score is below 10/12 or any axis is 0, revise `task_plan.md` and append a compact quality-loop note to `progress.md`, then re-evaluate, up to 2 iterations. If the threshold is still not met, set `status: paused` in task_plan.md so no skill picks it up by repo, then stop and report the unresolved decomposition gaps instead of presenting the plan as ready. Say the plan is paused, and that `/spec-workflow:decompose --plan {slug}` retries it once the gaps are fixed in spec.md.

---

## Step 7: Summary

Present to the user:

```
Plan decomposed: **{Plan Name}**
Location: {PLAN_DIR}/

Files:
  - spec.md (approved)
  - findings.md (populated)
  - task_plan.md (active)
  - progress.md

Next step: Run /spec-workflow:implement-plan --plan {slug} to start building.
```

---

## Guidelines

- Plan files go in the plan root at absolute paths. NEVER write plan files to the current working directory.
