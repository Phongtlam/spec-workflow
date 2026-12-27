---
name: spec
description: Research context (Jira, Figma, Confluence, codebase), write a spec.md with approval gate, and save findings.md to the plan root folder. Downstream skills (/spec-workflow:decompose, /spec-workflow:implement-plan) find the plan by repo or --plan.
argument-hint: "<plan-name> [--jira <ticket>] [--figma <url>] [--confluence <url>] [--repos <path1,path2>]"
user-invocable: true
allowed-tools: Write Edit Read Glob Grep Bash AskUserQuestion Agent Skill
model: opus
---

# Spec — Research + Synthesize + Approve

**Plan root:** `${PLAN_ROOT}` (from the `SPEC_WORKFLOW_ROOT` environment variable — required, see Root Resolution)
**Plans folder:** `${PLANS_DIR}` (= `${PLAN_ROOT}/plans`)

Flow:
1. **Setup** — name, repo, folder (Steps 1-6)
2. **Context gathering** — Jira, Figma, Confluence, codebase (Steps 7-8)
3. **Spec gate** — write spec.md, lock in open questions one at a time, get user approval (Steps 9-10)

After approval, user runs `/spec-workflow:decompose` to break the spec into phases.

## Root Resolution

Every plan lives under one root folder, set by the `SPEC_WORKFLOW_ROOT` environment variable. Any directory works: a plain folder, a synced folder, or an Obsidian vault. Plans go in `${PLANS_DIR}` (= `${PLAN_ROOT}/plans`).

At the start of the skill, run `echo "$SPEC_WORKFLOW_ROOT"`.

- **Set:** use it as `PLAN_ROOT`. If that directory does not exist, stop with: "`SPEC_WORKFLOW_ROOT` points to `{path}`, which does not exist. Create it, or fix the value in the `env` block of `~/.claude/settings.json`." Create `${PLANS_DIR}` if it is missing.
- **Unset:** the root is required. Never fall back to a default, the working directory, or the repo. Invoke `Skill("spec-workflow:setup")`, which asks for a folder, creates it, and saves it to settings. Continue with the `SPEC_WORKFLOW_ROOT=` path it reports. If the user cancels setup, stop with: "spec-workflow needs a plan root folder. Run `/spec-workflow:setup` when ready."

---

## Shared Conventions

### Frontmatter Template

All plan files use this structure (get today's date via `date +%Y-%m-%d`, and the author via `git config user.name`, falling back to `$USER` when it is empty):

```yaml
---
plan: "{Plan Name}"
type: {type}
author: "{author name}"
repo: {repo path or ""}
related_repos: []
created: {today}
updated: {today}
{extra fields}
tags:
  - plan
  - {tag}
---
```

`author` records who created the plan, so teammates sharing one plan root can tell whose plan is whose. Set it once at creation and never change it when someone else edits or resumes the plan.

The `related_repos` field is optional. Include it when the plan spans multiple repos. `repo` is always the primary repo. `related_repos` captures secondary repos for cross-repo context.

| File | `type` | Extra fields | `tag` |
|------|--------|-------------|-------|
| spec.md | spec | `status: draft` | spec |
| findings.md | findings | — | findings |

### MCP Error Policy

All MCP calls (Jira, Figma, Confluence) are optional. If any MCP server is unavailable or a call fails, log "{Service} unavailable, skipping" and continue. Never block the workflow on MCP failures.

### Plan RAG Policy

Plan memory comes from the MCP server named by `SPEC_WORKFLOW_RAG`. Run `echo "$SPEC_WORKFLOW_RAG"` once, call the result `{rag}`:

- **Unset:** `{rag}` is `obsidian-plan-rag`, the default.
- **`none`:** plan memory is off. Skip this policy and every plan RAG step below without logging anything.
- **Any other value:** that server name.

The server must provide the plan memory API documented in the README: `similar_plans` is required; `repo_memory`, `search_knowledge`, `get_plan_context`, `refresh_index` and `index_status` are optional. Its tools appear as `mcp__…{rag}__<tool>`. Read each tool's schema for its argument names, and skip any optional tool the server does not provide. Results cite `filePath`, `sourceLineStart` and `sourceLineEnd`.

- **`{rag}` is connected and has `similar_plans`:** use it as described below.
- **Default, not connected:** log "Plan RAG unavailable, skipping" and continue.
- **Set explicitly, but not connected or missing `similar_plans`:** tell the user once: "Plan RAG server `{rag}` (from `SPEC_WORKFLOW_RAG`) is not connected or does not provide `similar_plans`. Connect it, or run `/spec-workflow:setup` to choose another server or `none`." Log it and continue without plan memory. Never use a different server instead.

A failed RAG call never blocks the workflow: log it and continue.

Use it opportunistically. Start with `refresh_index` or `index_status` when freshness matters, then call `similar_plans` using the plan name, user description, Jira summary, and repo keywords. Prefer completed plans first when looking for reusable patterns. Call `search_knowledge` too, when the server provides it, for related notes outside the plans. Record useful returned snippets in `findings.md` under a **Prior Plan Memory** subsection with source file paths and line ranges.

Log any "unavailable" message in findings. Do not shell out to duplicate DB logic inside this skill.

### Template Loading

**Load planning-with-files templates once** at the start of Step 8, before any research:

```bash
ls -t ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/cache/*/planning-with-files/*/skills/planning-with-files/templates/*.md
```

Read the `findings.md` template — if several cached versions match, use the first (newest) copy of each. Strip HTML comments (`<!-- ... -->`). If the glob matches zero files, use the section headings described in Step 8e as a fallback structure.

---

## Step 1: Note Other Open Plans

Plans are independent — several can be open at once, even in the same repo. Never pause or modify another plan.

A plan is **open** when it has no `task_plan.md` yet (spec stage), or its `task_plan.md` `status` is neither `completed` nor `paused`. `spec.md` status never means finished.

If `$ARGUMENTS` is empty and the current repo already has open plans (matching `repo:` in `spec.md`, or `repo:` or `workspace:` in `task_plan.md`; only `task_plan.md` ever has `workspace:`), ask with AskUserQuestion: "This repo has open plans: **{name} ({author})**, …. Start a new spec, or continue one of them?" If they choose to continue one, follow **Continuing an Existing Plan** (Step 5) for it and do not go on to Step 2. Otherwise continue to Step 2.

---

## Step 2: Determine Plan Name and Parse Flags

Parse `$ARGUMENTS` for the plan name and optional flags:

| Flag | Purpose |
|------|---------|
| `--jira <ticket>` | Jira ticket key (e.g., DEV-1234) |
| `--figma <url>` | Figma design URL |
| `--confluence <url>` | Confluence page URL |
| `--repos <path1,path2,...>` | Comma-separated list of related repo paths |

Everything not a flag is the plan name.

If `$ARGUMENTS` is empty, skip flag parsing and ask the user for a plan name with AskUserQuestion.

---

## Step 3: Determine Repo Path

Run `git rev-parse --show-toplevel 2>/dev/null`. If detected, use as the primary `repo` path and confirm with the user. If not, ask: "What repo/project is this plan for? (path or 'none')"

Hooks and skills compare `repo` as an exact string, so store the output of `git -C {path} rev-parse --show-toplevel`. If the path is not a git repo, store its absolute path without a trailing slash; for 'none', store `""`.

If `--repos` was provided, split on commas and store absolute paths as `related_repos`. Validate each path exists. If any path is invalid, warn and skip it.

---

## Step 4: Generate Folder Slug

Lowercase the plan name, replace spaces/underscores with hyphens, remove special characters, collapse multiple hyphens, limit to 50 chars, trim trailing hyphens.

**Guard**: If the resulting slug is empty, ask the user for a different name.

---

## Step 5: Check if Plan Folder Already Exists

If `${PLANS_DIR}/{slug}/` exists:
- If `spec.md` exists inside, show that plan's name, author and repo, then ask: "A plan with this name already exists. Continue it, re-research and update it, or use a different name?"
  - Continue → follow **Continuing an Existing Plan** below.
  - Different name → ask for one and go back to Step 4.
  - Re-research → continue to Step 7. Rewrite spec.md, but keep `author`, `created`, `repo` and `related_repos` from the existing files (Step 3 may have detected a worktree; add any new `--repos`) and merge into findings.md instead of overwriting it: `/spec-workflow:implement-plan` adds discoveries there. If `task_plan.md` exists, say before starting that its phases will be out of date, set `status: paused` in it so no skill or hook picks it up by repo (Re-decompose makes it active again), and end Step 11 with: "Run `/spec-workflow:decompose --plan {slug}` and choose Re-decompose before building."
- If no spec.md: ask "A plan folder exists but has no spec. Continue creating the spec here?"

If `${PLAN_ROOT}/completed-plans/{slug}/` exists, an archived plan has this name: add `-2` (or the next free number) to the slug and say so. If `${PLANS_DIR}/{slug}-2/` (or a higher number) is already open, treat it as the existing plan and ask the question above instead.

**Continuing an Existing Plan** — pick the next step from the plan's stage:
- `spec.md` is `status: draft` (even if `task_plan.md` exists) → set `{PLAN_DIR}` to that folder, read `spec.md` and `findings.md`, and continue at Step 9c (open questions), then Step 10. If `task_plan.md` exists, end Step 11 with the Re-decompose line above.
- `task_plan.md` exists → invoke `Skill("spec-workflow:resume-plan")` with the plan's slug and stop.
- `spec.md` is `status: approved` → stop with: "This spec is approved. Run `/spec-workflow:decompose --plan {slug}` to break it into phases."

---

## Step 6: Create Plan Directory

```bash
mkdir -p "${PLANS_DIR}/{slug}"
```

This folder is `{PLAN_DIR}` from here on.

---

## Step 7: Interactive Context Collection

**Fast-path**: If at least one flag (`--jira`, `--figma`, `--confluence`) was provided AND a plan name exists, skip the AskUserQuestion and proceed directly to Step 8.

**Otherwise**, use AskUserQuestion:

> Setting up spec for **"{Plan Name}"** in repo `{repo path}`.
>
> What context do you have? Provide any combination:
> - **Jira ticket** (e.g., DEV-1234)
> - **Figma URL** (design link)
> - **Confluence page** (spec/doc URL)
> - **Description** of what you want to build

If flags were already parsed, list them as "Already collected: {list}" and ask only for additional context.

After the user responds, parse for Jira keys (`[A-Z]+-\d+`), Figma URLs (`figma.com/`), Confluence URLs (`atlassian.net/wiki/`), and remaining text as description.

---

## Step 8: Research

Load templates first (see "Template Loading" in Shared Conventions above).

### 8.0. Prior Plan Memory

Before external research, query the plan RAG if available (see Plan RAG Policy):

1. Call `similar_plans` with a compact text packet: plan name, user description, Jira summary if known, repo basename, and important domain keywords.
2. For the top relevant completed or active plans, call `get_plan_context` only when the search snippet is clearly useful.
   If the server provides `search_knowledge`, also call it once with the domain keywords to find related notes and docs outside the plans; keep only clearly relevant hits.
3. Keep concise findings, with citations like `{filePath}:{sourceLineStart}-{sourceLineEnd}`, for Step 8e to write.
4. Use prior memory as context, not authority. Current Jira/Figma/code evidence wins when sources conflict.

### Resolve Atlassian cloudId (if Jira or Confluence context provided)

Before calling any Atlassian MCP tool, resolve the cloudId: try passing the site hostname (e.g., `site.atlassian.net`) as `cloudId`. If that fails, call `mcp__atlassian__getAccessibleAtlassianResources()` to get the list.

### 8a-8d: Parallel Fetches

Steps 8a, 8b, 8c, and 8d are fully independent. **Execute ALL applicable fetches simultaneously in a single tool-call block.**

**8a. Jira** (if ticket provided): Fetch via Atlassian MCP (`getJiraIssue`, request markdown format). Extract summary, description, acceptance criteria, linked issues, labels.

**8b. Figma** (if URL provided): Extract design context for the spec. Implementation should NOT need to rediscover Figma requirements.

**Tier 1 — Direct context (if URL has `node-id`):**
- Extract `fileKey` and `nodeId` from the URL.
- Call `get_design_context` with both.
- If successful, also call `search_design_system` with component-relevant keywords.

**Tier 2 — Design system search (if no `node-id` OR Tier 1 failed):**
- Call `search_design_system` with keywords derived from the plan name and Jira summary.
- Call `get_libraries` on the fileKey to identify which libraries are in use.

**Circuit breaker — after exhausting applicable tiers, move on.** Do NOT retry with root node IDs (`0:1`, `0:0`), random node guesses, or `get_metadata` on files without node IDs.

**Extract concrete values** for each component or screen discovered:
- Colors (hex/rgb, mapped to tokens), Spacing (px), Typography (family, size, weight, line-height), Border (radius, width, color), Shadows, Sizes, States (hover, focus, disabled, error)

Record under **Design System Findings** → **Extracted Values** in findings.md.

**8c. Confluence** (if URL provided): Fetch via Atlassian MCP (`getConfluencePage`, request markdown format). Capture spec content, requirements, architecture notes.

**8d. Codebase** (if repo detected): Launch an Agent (`subagent_type: "Explore"`, `model: "opus"`: a better spec makes the build cheaper) for the primary repo and one for each `related_repos` path, in parallel, to search the repo for patterns relevant to the plan — existing components, test patterns, routing, API patterns, key files.

### 8e. Write findings.md

Using the findings.md template loaded earlier, populate sections:
- **Requirements**: From Jira AC, user description, Confluence spec
- **Research Findings**: From codebase exploration — existing patterns, relevant files, tech stack
- **Design System Findings**: From Figma — component names, token names, variant states, library sources. Include **Extracted Values** subsection with concrete design values.
- **Technical Decisions**: Obvious architecture choices (leave empty if too early)
- **Prior Plan Memory**: From Step 8.0, with citations, plus any "unavailable" messages (omit when plan memory is off)
- **Resources**: Jira URL, Figma URL, Confluence URL, key file paths

Prepend frontmatter (see Shared Conventions) and write to `{PLAN_DIR}/findings.md`. When re-researching, merge into the existing file and keep the frontmatter fields named in Step 5.

---

## Step 9: Write spec.md

Synthesize research into a concise spec. Prepend frontmatter (see Shared Conventions, `status: draft`). Write to `{PLAN_DIR}/spec.md`. When re-researching, keep the frontmatter fields named in Step 5, every **Key Decisions** row and every `(deferred by user)` question. If new research contradicts one, add it to **Open Questions** instead of changing it.

### Spec Structure

| Section | Content | Source |
|---------|---------|--------|
| **Objective** | What (1 sentence) + Why (1 sentence) | Jira summary + user description + Confluence |
| **Success Criteria** | 3-5 measurable outcomes | Jira AC, user goals, Figma completeness |
| **Boundaries** | Always Do / Needs Approval / Never Do | Codebase conventions + user constraints |
| **Open Questions** | Unresolved decisions | Research gaps, ambiguous requirements |
| **Dependencies** | External blockers | Jira linked issues, missing APIs, pending design |
| **Key Decisions** | Table: Decision, Options, Chosen, Rationale | Research trade-offs; mark "TBD" where user input needed |

---

## Step 9b: Spec Quality Loop

Before showing the spec to the user, score `{PLAN_DIR}/spec.md` in a fresh pass, 0-2 per axis, with concrete findings rather than "better/worse". Revise only the weaknesses found. Ask the user only about a scope, product or safety decision that the context cannot answer.

Rubric:

| Axis | Check |
|------|-------|
| Objective clarity | The what and why are clear, scoped, and not overloaded. |
| Source coverage | Jira, Figma, Confluence, codebase, and user description are represented when available. |
| Verifiability | Success criteria are measurable enough to drive tests or targeted checks. |
| Boundaries | Always Do / Needs Approval / Never Do are explicit and actionable. |
| Decision quality | Key decisions have options, chosen direction, and rationale; true unknowns remain open questions. |
| Implementation readiness | A downstream decomposer can identify likely phases, risks, and dependencies without re-researching. |

If the score is below 10/12 or any axis is 0, revise `{PLAN_DIR}/spec.md` in place and re-evaluate, up to 2 iterations. Keep the final spec concise. If the threshold is still not met after 2 iterations, proceed to Step 10 but include the unresolved quality gaps in the approval-gate summary so the user can decide whether to revise or approve.

---

## Step 9c: Lock In Open Questions (one at a time)

Before the approval gate, resolve every item in **Open Questions** and every `TBD` in **Key Decisions** with the user. Skip this step only if both are empty.

1. Collect the list. Order by impact: questions that change scope or architecture first, cosmetic/detail questions last. Tell the user: "{N} open questions to lock in before approval."
2. Ask **exactly one question per AskUserQuestion call** — never batch multiple questions into one call. For each question:
   - Give 1-2 sentences of context (why it matters, what research found).
   - Offer 2-4 concrete options; put the recommended option first with "(Recommended)" appended to its label and a one-line rationale in its description.
   - Header: `Q{i}/{N}`.
3. After each answer, immediately update `{PLAN_DIR}/spec.md`:
   - Remove the question from **Open Questions**.
   - Record it in **Key Decisions** (Decision, Options, Chosen = user's answer, Rationale = user's reason or the recommendation rationale). Replace any matching `TBD`.
   - Propagate the answer into affected sections (Success Criteria, Boundaries, Dependencies).
4. If an answer makes later questions moot, drop them. If it raises a new question, append it to the queue and update N.
5. If the user answers "defer" / "decide later", keep it in **Open Questions** marked `(deferred by user)`, remove any matching `TBD` row from **Key Decisions**, and move on.

Do not proceed to Step 10 until the queue is empty (every question answered or explicitly deferred).

---

## Step 10: Spec Review Gate

Read back `{PLAN_DIR}/spec.md` and display its content inline. Use AskUserQuestion with 3 options:

- **"Approve — finalize"** → Update spec.md frontmatter `status: approved` and `updated:` date. Continue to Step 11.
- **"Revise — I have feedback"** → Ask follow-up: "What changes?" Rewrite spec.md incorporating feedback. If the rewrite introduces new open questions or `TBD`s, run Step 9c on them. Loop back.
- **"Add more context"** → Ask what to add. Process new inputs through Step 8 (parallel fetches for new items only). **Merge** new findings into existing findings.md (append, don't overwrite). Rewrite spec.md with enriched context. Loop back.

**Bound**: After 3 revisions, offer: "Would you like to approve the current spec, or edit spec.md directly at `{PLAN_DIR}/spec.md`?"

---

## Step 11: Finish

Present summary:

```
Spec created: **{Plan Name}**
Location: {PLAN_DIR}/

Files:
  - spec.md (approved)
  - findings.md (populated)

Next step: Run /spec-workflow:decompose --plan {slug} to break this spec into implementation phases.
```

---

## Guidelines

- Plan files go in the plan root at absolute paths. NEVER write plan files to the current working directory.
- Always update the `updated` frontmatter date when modifying plan files.
- `/spec-workflow:decompose` and `/spec-workflow:implement-plan` find this plan by its `repo:` frontmatter or by `--plan {slug}`, so `repo` must be set whenever a repo exists.
