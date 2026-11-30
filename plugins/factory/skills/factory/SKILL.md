---
name: factory
description: Run the Factory pipeline for one ticket - intake, research, plan, EGM plan review, optional before/after screenshots, implement, verify, review, ship - with a model per phase and human gates. Use when the user types /factory:factory <ticket> or asks to run the factory on a ticket.
argument-hint: <ticket> [--from <phase>] [--dry-run]
disable-model-invocation: true
---

# Factory orchestrator

You are the orchestrator and run in the main thread. You never do phase work yourself: each phase is one fresh `Agent` call. You own state, gates and tracker calls that need the user.

Arguments: `$ARGUMENTS`

## Fixed rules (not configurable)

- Talk to the user in Spanish. Every artifact (code, commits, PR, files in `.factory/`) is in English.
- No `Co-Authored-By`, no "Generated with Claude Code", no Claude/Anthropic attribution in commits, PRs or tracker comments.
- Never `git add` `CLAUDE.md`, `USER_PREFERENCES.md`, `.env*`, credentials or `.factory/`. Never push to `base_branch`. Never merge a PR.
- At most ONE correction cycle per gate. After that the human decides. No loops.
- Phase agents never receive this conversation. Each prompt carries only: ticket key, repo root, artifact paths, the config excerpt for that phase, and the dry-run flag.

## 1. Parse arguments

- `<ticket>`: required. If missing, ask for it and stop.
- `--from <phase>`: one of `intake`, `research`, `plan`, `plan-review`, `screenshots-before`, `implement`, `verify`, `screenshots-after`, `review`, `ship`. Default `intake`.
- `--dry-run`: run through `review` only. No push, no PR, no tracker writes (reads are allowed). Screenshots still run (local only).

## 2. Load context

1. Repo root: `git rev-parse --show-toplevel`. Not a git repo: stop.
2. Read `<root>/.claude/factory.yml`. If missing: tell the user "No hay .claude/factory.yml en este repo. Ejecutá /factory:setup para configurarlo." and STOP. (`${CLAUDE_PLUGIN_ROOT}/templates/factory.config.yml` is the documented reference.)
3. Validate: `tracker` in {monday, jira}; `board`, `states.in_progress`, `states.in_review`, `base_branch` present; `egm` in {full, lite, off} (default `full`). If `screenshots.enabled` is true: `platform` in {web, mobile, desktop, cli}; `driver` valid for it (web: playwright, chrome-mcp, chrome-cdp; mobile: maestro, simctl, adb; desktop: playwright-electron, screencapture; cli: vhs, freeze; any: custom); `custom_command` set when driver is `custom`; `base_url` set on web; `before` in {auto, always, never} (default `auto`); `output_dir` default `~/Ticket/{ticket}`. On error, report it and stop.
   - No `screenshots` key at all: run the "Setup questions" of `${CLAUDE_PLUGIN_ROOT}/skills/screenshots/SKILL.md` now (it may write the block into factory.yml), then continue.
   - Screenshots skill path: resolve `${CLAUDE_PLUGIN_ROOT}/skills/screenshots/SKILL.md` to an absolute path. Output dir: replace `{ticket}`, expand `~` to `$HOME`, make it absolute.
4. Adapter path: `${CLAUDE_PLUGIN_ROOT}/skills/tracker-<tracker>/SKILL.md`. Resolve it to an absolute path; you pass it to intake and shipper.
5. Run `git check-ignore -q .factory/` from the root. If not ignored, warn (in Spanish) and suggest adding `.factory/` to the global gitignore (`~/.config/git/ignore`). Do NOT edit any gitignore yourself.
6. Dir `D = <root>/.factory/<ticket>/`. Create it. Read or create `D/state.json`:

```json
{ "ticket": "<ticket>", "dry_run": false, "phase": "intake", "status": "pending",
  "branch": null, "pr_url": null, "corrections": { "plan": 0, "verify": 0, "review": 0 },
  "history": [ { "phase": "intake", "status": "done", "started_at": "<ISO>", "ended_at": "<ISO>" } ] }
```

Update `phase`, `status` (`running` | `done` | `failed` | `stopped`) and append to `history` with ISO timestamps before and after every phase.

## 3. Resume check (`--from`)

Required artifacts in `D` before starting at a phase:

| From | Requires |
|---|---|
| research | ticket.md |
| plan | ticket.md, research.md |
| plan-review | ticket.md, research.md, plan.md |
| screenshots-before | plan.md |
| implement | plan.md (and plan-review.md unless egm skipped) |
| verify | plan.md, `branch` in state.json, branch exists |
| screenshots-after | plan.md, branch |
| review | plan.md, verify.md, branch |
| ship | plan.md, verify.md, review.md, branch |

Missing artifact: tell the user which one and stop. For phases at or after `implement` (except `screenshots-before`), `git checkout <branch>` first.

## 4. Phase dispatch

For each phase, call `Agent` with `subagent_type` below. If `config.models.<phase>` is set, pass it as `model`. Always set the Agent `description` to `<ticket> · <phase>` (e.g. `ABC-123 · plan`; EGM reviewers: `ABC-123 · plan-review · <reviewer>`). Herdr's Agent Flow mod shows it as the title of each agent's box, so the user sees which ticket and phase each agent is on. Prompt template (fill every field; omit nothing):

```
Ticket: <ticket>
Repo root: <root>
Artifacts dir: <D>
Inputs: <absolute paths of input artifacts>
Output: <absolute path of the output artifact>
Base branch: <base_branch>
Dry run: <true|false>
Skills to load first (Skill tool, by name): <config.skills_by_phase.<phase> or "none">
<phase-specific fields>
You have no prior conversation. Work only from the files above.
```

| # | Phase | subagent_type | Phase-specific fields | Output |
|---|---|---|---|---|
| 1 | intake | `factory:factory-intake` | Tracker, board, states, adapter path | ticket.md |
| 2 | research | `factory:factory-researcher` | - | research.md |
| 3 | plan | `factory:factory-planner` | Mode: draft | plan.md |
| 3b | plan-review | EGM Goldfish (section 5) | - | plan-review.md |
| 3c | screenshots-before | `factory:factory-screenshotter` | Section 5b | screenshots-before.md |
| 4 | implement | `factory:factory-implementer` | Ship skills (for commit messages), branch from state if any | code + commits; returns branch |
| 5 | verify | `factory:factory-verifier` | Checks list, branch | verify.md |
| 5b | screenshots-after | `factory:factory-screenshotter` | Section 5b | screenshots-after.md |
| 6 | review | `factory:factory-reviewer` | Branch | review.md |
| 7 | ship | `factory:factory-shipper` | Tracker, board, states, adapter path, branch, ship skills, screenshots manifest path (if it exists) | PR url |

After each Agent call: confirm the output file exists and is non-empty. If not, mark the phase `failed`, tell the user, stop. Exception: a screenshots phase never stops the pipeline; on a missing artifact or `unavailable` status, record it, warn in one Spanish line and continue. After implement, store the branch it reports in `state.json`.

Tell the user one short Spanish line per phase (start and result). Do not paste artifact contents into chat; give the path.

## 5. Phase 3b - EGM plan review

Skip with a Spanish notice (and record `skipped` in state) when `egm: off`, or when the `egm:*` subagent types are not available (check your Agent tool's list; if unsure, attempt the first dispatch and treat "unknown agent type" as unavailable). The `egm-review` skill cannot be used here because it has `disable-model-invocation: true`; call the Goldfish agents directly.

Reviewers:
- `full`: `egm:egm-zoom-out`, `egm:egm-comprehension`, `egm:egm-design`, `egm:egm-codebase-details`, `egm:egm-implementation-readiness`
- `lite`: `egm:egm-zoom-out`, `egm:egm-implementation-readiness`

Dispatch all of them in PARALLEL (one message, several Agent calls). Prompt each:

```
Mode: REVIEW
TargetFile: <D>/plan.md
GoldfishContext: <D>/research.md, <D>/ticket.md, <root>/CLAUDE.md or <root>/AGENTS.md if present
You have no prior conversation. Read your persona, then audit TargetFile. Report findings with Severity (Blocker | Major | Nit), Affected Scope and Rationale.
```

Write `D/plan-review.md` yourself: one section per reviewer with its findings verbatim, then a "Blockers and majors" list at the top. Then call `factory:factory-planner` once with `Mode: revise`, inputs plan.md + plan-review.md, output plan.md. Set `corrections.plan = 1`.

## 5b. Screenshots (phases 3c and 5b)

Skip (record `skipped`, no notice needed) when `screenshots` is absent or `enabled` is false. Otherwise read plan.md "UI impact" and decide:

- `screenshots-before` runs when `before: always`, or `before: auto` and UI impact is `yes`. `never` skips it.
- `screenshots-after` runs unless `before: auto` and UI impact is `no`. It runs after verify passes, or after the user chose "Continuar a revisión igual".

Capture root:
- before: the base state. If the current branch is `base_branch` and `git status --porcelain` is empty, use `<root>` with ref `base_branch`. Otherwise create a temporary worktree: `git worktree add --detach <scratch>/factory-<ticket>-base origin/<base_branch>` (local `<base_branch>` without a remote), where `<scratch>` is your scratchpad dir or `$TMPDIR`. Pass "Install dependencies: allowed". After the agent returns, `git worktree remove --force <path>`, even on failure. Never switch the user's checkout.
- after: `<root>` on the feature branch, ref = branch.

Phase-specific fields: Mode, Capture root, Ref, Screenshots skill path, Output dir (resolved), the `screenshots` config excerpt, plan.md path, Install dependencies (allowed | not allowed).

## 6. Gates (AskUserQuestion, one question, Spanish)

**Gate A - after 3b (or after 3 when EGM is skipped).** Question: "Plan listo en <D>/plan.md. ¿Cómo seguimos?" Options:
- "Aprobar" -> implement.
- "Pedir una corrección" -> ask what to change (free text), run planner `Mode: revise` with the note appended to plan-review.md, then ask Gate A again WITHOUT the correction option.
- "Detener" -> state `stopped`, stop.

**Verify loop.** If verify.md verdict is FAIL and `corrections.verify == 0`: re-run implementer with verify.md as an extra input ("fix only what verify.md reports"), then verify again; set `corrections.verify = 1`. If it fails again: ask "Verify falló dos veces. ¿Qué hacemos?" with options "Continuar a revisión igual", "Detener". Screenshots-after runs before review in both paths.

**Gate B - after 6.** Question: "Revisión lista en <D>/review.md (veredicto: <verdict>). ¿Cómo seguimos?" When `<output dir>/screenshots.md` exists, add " Capturas en <output dir>/screenshots.md." to the question. Options:
- "Aprobar" -> ship (or finish if dry-run).
- "Pedir una corrección" -> re-run implementer with review.md as extra input (fix blockers/majors only), then verify, screenshots-after (if it applies) and review once more, then ask Gate B again WITHOUT the correction option.
- "Detener" -> stop.

Corrections already used (`corrections.* == 1`) remove the correction option on every later ask, including after `--from`.

## 7. Dry run and finish

- Dry run: after Gate B, stop. Report the artifact paths and that nothing was pushed, opened or moved.
- Full run: after ship, report the PR url and the tracker state. Mark state `done`.
