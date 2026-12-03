---
name: factory
description: Run the Factory pipeline for one ticket - intake, research, plan, EGM plan review, optional before/after screenshots, implement, verify, review, config, ship - with a model per phase and human gates. Use when the user types /factory:factory <ticket> or asks to run the factory on a ticket.
argument-hint: <ticket> [--from <phase>] [--base <branch>] [--dry-run]
disable-model-invocation: true
---

# Factory orchestrator

You are the orchestrator and run in the main thread. You never do phase work yourself: each phase is one fresh `Agent` call. You own state, gates and tracker calls that need the user.

Arguments: `$ARGUMENTS`

## Fixed rules (not configurable)

- Talk to the user in Spanish. Every artifact (code, commits, PR, files in `.factory/`) is in English.
- No `Co-Authored-By`, no "Generated with Claude Code", no Claude/Anthropic attribution in commits, PRs or tracker comments.
- Never `git add` `CLAUDE.md`, `USER_PREFERENCES.md`, `.env*`, credentials or `.factory/`. Never push to the resolved base branch (`state.base_branch`). Never merge a PR. Never apply a config change without the human's explicit approval of that change. Never write credentials anywhere; environments are URLs only.
- At most ONE correction cycle per gate. After that the human decides. No loops.
- Phase agents never receive this conversation. Each prompt carries only: ticket key, repo root, artifact paths, the config excerpt for that phase, and the dry-run flag.

## 1. Parse arguments

- `<ticket>`: required. If missing, ask for it and stop.
- `--from <phase>`: one of `intake`, `research`, `plan`, `plan-review`, `screenshots-before`, `implement`, `verify`, `screenshots-after`, `review`, `config`, `ship`. Default `intake`.
- `--base <branch>`: force the base branch for this ticket (highest priority, section 4a).
- `--dry-run`: run through `review` only (`config-only`: through the config step, presenting changes without applying them). No push, no PR, no config applied, no tracker writes (reads are allowed). Screenshots still run (read-only on remote environments).

## 2. Load context

1. Repo root: `git rev-parse --show-toplevel`. Not a git repo: stop.
2. Read `<root>/.claude/factory.yml`. If missing: tell the user "No hay .claude/factory.yml en este repo. Ejecutá /factory:setup para configurarlo." and STOP. (`${CLAUDE_PLUGIN_ROOT}/templates/factory.config.yml` is the documented reference.)
3. Validate: `tracker` in {monday, jira}; `board`, `states.in_progress`, `states.in_review`, `base_branch` present; `egm` in {full, lite, off} (default `full`). If `screenshots.enabled` is true: `platform` in {web, mobile, desktop, cli}; `driver` valid for it (web: playwright, chrome-mcp, chrome-cdp; mobile: maestro, simctl, adb; desktop: playwright-electron, screencapture; cli: vhs, freeze; any: custom); `custom_command` set when driver is `custom`; `base_url` set on web unless `screenshots.environment` is set; `environment`, when set, names a key of `environments`; `before` in {auto, always, never} (default `auto`); `output_dir` default `~/Ticket/{ticket}`. Optional `assignment`: `assign_on_start` boolean (default `true`), `people_column` non-empty string (monday only). Optional `start_requirements`: `on_fail` in {ask, stop, warn} (default `ask`); `checks` a list where each item has exactly one of `field` (non-empty name), `section` (a ticket.md section name), `no_open_links` (non-empty link type name), `status_in` (non-empty list). Optional `estimate`: `field` non-empty, `unit` in {hours, days, points} (default `hours`), `tolerance` a number >= 0 (default `25`). Optional `base_branch_by_parent`: map of non-empty parent key (Jira key or monday item name) -> non-empty branch name. Optional `clients`: list of non-empty names. Optional `environments`: map of name -> `{ base_url, ready?, start?, login?, notes? }`; `base_url` required; `login` in {user-session, none} (default `none`); an environment is remote when the `base_url` host is not `localhost`, `127.0.0.1` or `0.0.0.0`, and a remote one must not have `start`; `base_url` containing `{client}` requires `clients`; no `base_url` may carry userinfo (`user:pass@`) or secret-looking query params (`token`, `key`, `password`, `secret`). On error, report it and stop.
   - No `screenshots` key at all: run the "Setup questions" of `${CLAUDE_PLUGIN_ROOT}/skills/screenshots/SKILL.md` now (it may write the block into factory.yml), then continue.
   - Screenshots skill path: resolve `${CLAUDE_PLUGIN_ROOT}/skills/screenshots/SKILL.md` to an absolute path. Output dir: replace `{ticket}`, expand `~` to `$HOME`, make it absolute.
4. Adapter path: `${CLAUDE_PLUGIN_ROOT}/skills/tracker-<tracker>/SKILL.md`. Resolve it to an absolute path; you pass it to intake and shipper.
5. Run `git check-ignore -q .factory/` from the root. If not ignored, warn (in Spanish) and suggest adding `.factory/` to the global gitignore (`~/.config/git/ignore`). Do NOT edit any gitignore yourself.
6. Dir `D = <root>/.factory/<ticket>/`. Create it. Read or create `D/state.json`:

```json
{ "ticket": "<ticket>", "dry_run": false, "phase": "intake", "status": "pending",
  "base_branch": null, "base_branch_source": null, "change_type": null,
  "environment": null, "client": null,
  "readiness": null, "claim": null, "estimate_check": null,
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
| config | plan.md, `change_type` in state.json is `config-only` or `mixed` (mixed also: review.md, branch) |
| ship | plan.md, verify.md, review.md, branch (`config-only`: plan.md, config.md; `mixed`: also config.md) |

Missing artifact: tell the user which one and stop. For phases at or after `implement` (except `screenshots-before`), `git checkout <branch>` first (not for `config-only`). Any `--from` after `intake` reuses `state.base_branch`; when it is null (older state), resolve it now (section 4a). `--base` overrides it and is recorded with source `flag`.

## 4. Phase dispatch

For each phase, call `Agent` with `subagent_type` below. If `config.models.<phase>` is set, pass it as `model`. Always set the Agent `description` to `<ticket> · <phase>` (e.g. `ABC-123 · plan`; EGM reviewers: `ABC-123 · plan-review · <reviewer>`). Herdr's Agent Flow mod shows it as the title of each agent's box, so the user sees which ticket and phase each agent is on. Prompt template (fill every field; omit nothing):

```
Ticket: <ticket>
Repo root: <root>
Artifacts dir: <D>
Inputs: <absolute paths of input artifacts>
Output: <absolute path of the output artifact>
Base branch: <state.base_branch>
Base ref: <origin/<state.base_branch>, or <state.base_branch> when the repo has no origin>
Dry run: <true|false>
Skills to load first (Skill tool, by name): <config.skills_by_phase.<phase> or "none">
<phase-specific fields>
You have no prior conversation. Work only from the files above.
```

| # | Phase | subagent_type | Phase-specific fields | Output |
|---|---|---|---|---|
| 1 | intake | `factory:factory-intake` | Tracker, board, adapter path, `assignment.people_column` (monday), `estimate` excerpt (or "none") | ticket.md (read-only; start checks and claim follow in 4.1) |
| 2 | research | `factory:factory-researcher` | - | research.md |
| 3 | plan | `factory:factory-planner` | Mode: draft, `environments` + `clients` excerpt, `screenshots.environment` (or "none"), `estimate` excerpt (or "none") | plan.md |
| 3b | plan-review | EGM Goldfish (section 5) | - | plan-review.md |
| 3c | screenshots-before | `factory:factory-screenshotter` | Section 5b | screenshots-before.md |
| 4 | implement | `factory:factory-implementer` | Ship skills (for commit messages), branch from state if any | code + commits; returns branch |
| 5 | verify | `factory:factory-verifier` | Checks list, branch | verify.md |
| 5b | screenshots-after | `factory:factory-screenshotter` | Section 5b | screenshots-after.md |
| 6 | review | `factory:factory-reviewer` | Branch | review.md |
| 6b | config | main thread (section 5c) | - | config.md |
| 7 | ship | `factory:factory-shipper` | Mode (`code` \| `config-only`), tracker, board, states, adapter path, branch, ship skills, screenshots manifest path (if it exists), config.md path (if it exists) | PR url, or tracker comment |

After each Agent call: confirm the output file exists and is non-empty. If not, mark the phase `failed`, tell the user, stop. Exception: a screenshots phase never stops the pipeline; on a missing artifact or `unavailable` status, record it, warn in one Spanish line and continue. After implement, store the branch it reports in `state.json`.

Tell the user one short Spanish line per phase (start and result). Do not paste artifact contents into chat; give the path.

## 4.1 Start checks and claim (main thread, right after intake, before 4a)

Runs once per ticket, when the intake phase ran (not on `--from` a later phase). You do it yourself with the adapter, because it may need to ask the user. Start checks run first: nothing is moved or assigned until they pass or the user overrides them.

0. **Start requirements** (only when `start_requirements` is set). Evaluate every check:
   - `field: <name>`: `fields(ticket, [name])` returns a non-empty value. A name the tracker does not have fails with "field not found" and the closest names.
   - `section: <name>`: that ticket.md section exists and is not "None", "None stated" or empty.
   - `no_open_links: <type>`: `open_links(ticket, type)` is empty; otherwise list the open keys with their status.
   - `status_in: [..]`: ticket.md "Status" equals one of them (case-insensitive).

   All pass: continue. Failures, by `on_fail`:
   - `warn`: one Spanish line listing them, continue.
   - `stop`: list them, state `stopped`, stop.
   - `ask`: list them and ask (AskUserQuestion) "<ticket> no cumple los requisitos para empezar. ¿Qué hacemos?" Options:
     - "Comentar en el ticket y detener" -> `comment(ticket, ...)`: English, plain text, lists what is missing and asks for it before work starts. State `stopped`, stop.
     - "Arrancar igual" -> ask the reason (free text), then `comment(ticket, ...)`: "Work started without: <list>. Reason: <reason>." Continue.
     - "Detener" -> state `stopped`, stop. Nothing commented, moved or assigned.
   Dry run: list the failures in one Spanish line, ask nothing, comment nothing, continue.
   Persist `readiness` in state.json: `{ "failed": [<check: reason>], "decision": "passed" | "warned" | "override" | "stopped", "reason": <text or null> }`.
1. `me = whoami()`, `owner = assignee(ticket)`. Ids stay in memory; never write them to any file.
2. `owner` set and `owner.id != me.id`: ask (AskUserQuestion) "<ticket> está asignado a <owner.name>. ¿Seguro que querés trabajarlo? Se va a mover a <states.in_progress> y se te va a asignar." Options:
   - "Sí, tomarlo" -> continue; assignment is mandatory in this case, whatever `assign_on_start` says.
   - "No, detener" -> state `stopped`, stop. Nothing was moved or assigned.
   In dry run, do not ask: warn in one Spanish line that it belongs to <owner.name> and that nothing is moved or assigned.
3. Not dry run: `move(ticket, "in_progress")`; then `assign(ticket, me)` when `assign_on_start` is true (default) or the user confirmed taking it in step 2. A failed `assign` after a successful move: tell the user and ask "¿Seguimos sin asignar?" - "Seguir" / "Detener".
4. Persist `claim` in state.json: `{ "previous_owner": <owner.name or null>, "taken_over": true|false, "moved": true|false, "assigned": true|false }` (display names only). Tell the user one Spanish line: status and assignee now.

## 4a. Resolve the base branch (after intake, before research)

Once per ticket; skip when `state.base_branch` is set and no `--base` was given. Intake runs before it with `Base branch: unresolved` and no Base ref.

1. `--base <branch>` -> source `flag`.
2. Else walk ticket.md "Parent chain" nearest first (parent, its parent, ... up to the epic). The first entry whose key (Jira, case-insensitive) or item name (monday, trimmed, case-insensitive) is a key of `base_branch_by_parent` wins -> source `parent:<KEY>`.
3. Else `base_branch` -> source `default`.

Validate: `git ls-remote --exit-code --heads origin <branch>` (no `origin` remote: `git rev-parse --verify <branch>`). Not found: mark state `failed`, tell the user which branch and source, stop. Persist `base_branch` and `base_branch_source` in state.json. Never derive the base from ticket.md "Branch mentions"; only show them at Gate A.

## 4b. Flow by change type

After Gate A, read plan.md "Change type" (missing = `code`) and "Test environment" (environment name, client). Persist `change_type`, `environment`, `client`.

- `code`: 3c, 4, 5, 5b, 6, Gate B, 7.
- `config-only`: 3c, 6b, 5b, 7 with `Mode: config-only`. No implement, verify, review, branch, push or PR.
- `mixed`: the `code` flow, then 6b after Gate B, then 7.

On a remote environment, "after" means the change is applied there: `screenshots-after` runs after 6b (`config-only`, `mixed`); for `code` it is skipped with the note "change not deployed to <environment>".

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

Environment: `state.environment` when it names a key of `environments`, else `screenshots.environment`, else none (use the `screenshots` block as is). With an environment, the effective excerpt is the `screenshots` block with `base_url` (`{client}` replaced by `state.client`), `ready`, `start` and `login` taken from it. Remote with `login: user-session`: keep the driver if it is `chrome-mcp` or `chrome-cdp`, else use `chrome-mcp`.

Capture root:
- Remote environment: `<root>`, ref `<environment>[/<client>]`, "Install dependencies: not allowed", no worktree. Before = the environment's current state before the change; after = after 6b applied it. Never start or stop anything.
- before (local): the base state. If the current branch is `state.base_branch` and `git status --porcelain` is empty, use `<root>` with ref `state.base_branch`. Otherwise create a temporary worktree: `git worktree add --detach <scratch>/factory-<ticket>-base <Base ref>`, where `<scratch>` is your scratchpad dir or `$TMPDIR`. Pass "Install dependencies: allowed". After the agent returns, `git worktree remove --force <path>`, even on failure. Never switch the user's checkout.
- after (local): `<root>` on the feature branch, ref = branch.

Phase-specific fields: Mode, Capture root, Ref, Environment (`<name> (local|remote)[, client <client>]` or "none"), Screenshots skill path, Output dir (resolved), the effective `screenshots` config excerpt, plan.md path, Install dependencies (allowed | not allowed).

## 5c. Config step (phase 6b, main thread)

Runs for `config-only` and `mixed`. You do it yourself, not a subagent: it needs the user's session and approval.

1. Read plan.md "Config changes" (where, what, before, after, environment). Empty: mark `failed` and stop.
2. For each change, in order, show it in Spanish (environment and client, where, setting, before -> after) and ask (AskUserQuestion): "Cambio <n>/<total>. ¿Lo aplicamos?" - "Aplicar" / "Lo aplico yo" / "Omitir" / "Detener". Dry run: show every change, ask nothing, apply nothing.
   - Aplicar: apply only that change in the environment, through the user's own session (Claude in Chrome tools, loaded with ToolSearch) when it is a web admin behind `login: user-session`. First read the current value; when it differs from "before", do not apply: show it and ask again with "Aplicar igual" / "Omitir" / "Detener". Read the value back afterwards. If you cannot apply it yourself, fall through to manual steps.
   - Lo aplico yo: print exact numbered manual steps (URL, navigation, field, value), then ask "¿Listo?" - "Hecho" / "Omitir".
   - Detener: state `stopped`, stop.
3. Write `D/config.md`: environment, client, then one line per change: `<where> - <setting>: <before> -> <after> - applied | applied manually | skipped | dry run`, with the read-back value when known.

Never apply a change that was not approved in this step, never batch approvals, never enter or store credentials.

## 6. Gates (AskUserQuestion, one question, Spanish)

**Estimate check - right before Gate A** (only when `estimate` is set). Read plan.md "Effort estimate". Tell the user in one Spanish line: ticket estimate, plan estimate and delta. When the ticket has an estimate and the plan exceeds it by more than `estimate.tolerance` percent, ask "El plan estima <plan> contra <ticket estimate> del ticket (+<delta>%). ¿Comentamos el desvío en el ticket?" - "Comentar" / "No comentar". Comentar -> `comment(ticket, ...)`: English, plain text, both estimates, the delta and the drivers listed in plan.md. Dry run: show the line, ask nothing, comment nothing. Persist `estimate_check` in state.json: `{ "ticket": <value or null>, "plan": <value>, "delta_pct": <n or null>, "commented": true|false }`.

**Gate A - after 3b (or after 3 when EGM is skipped).** First tell the user, in Spanish: base branch and source (`state.base_branch`, `state.base_branch_source`), change type, test environment (and client), and every ticket.md "Branch mentions" entry verbatim (or "ninguna"). Question: "Plan listo en <D>/plan.md. ¿Cómo seguimos?" Options:
- "Aprobar" -> section 4b. If the environment's `base_url` has `{client}` and plan.md gives no client, ask "¿Qué cliente?" (options from `clients`, free text above 4) and persist it.
- "Pedir una corrección" -> ask what to change (free text), run planner `Mode: revise` with the note appended to plan-review.md, then ask Gate A again WITHOUT the correction option.
- "Cambiar rama base" -> ask the branch (free text), validate it as in 4a, persist with source `gate`, then ask Gate A again WITHOUT this option.
- "Detener" -> state `stopped`, stop.

**Verify loop.** If verify.md verdict is FAIL and `corrections.verify == 0`: re-run implementer with verify.md as an extra input ("fix only what verify.md reports"), then verify again; set `corrections.verify = 1`. If it fails again: ask "Verify falló dos veces. ¿Qué hacemos?" with options "Continuar a revisión igual", "Detener". Screenshots-after runs before review in both paths.

**Gate B - after 6.** Question: "Revisión lista en <D>/review.md (veredicto: <verdict>). ¿Cómo seguimos?" When `<output dir>/screenshots.md` exists, add " Capturas en <output dir>/screenshots.md." to the question. Options:
- "Aprobar" -> ship (`mixed`: config step first; or finish if dry-run).
- "Pedir una corrección" -> re-run implementer with review.md as extra input (fix blockers/majors only), then verify, screenshots-after (if it applies) and review once more, then ask Gate B again WITHOUT the correction option.
- "Detener" -> stop.

Corrections already used (`corrections.* == 1`) remove the correction option on every later ask, including after `--from`.

## 7. Dry run and finish

- Dry run: after Gate B (`config-only`: after the config step), stop. Report the artifact paths and that nothing was pushed, opened, applied or moved.
- Full run: after ship, report the PR url (`config-only`: the config.md path and that no PR was opened) and the tracker state. Mark state `done`.
- Summary line: always include "Base branch: <state.base_branch> (<state.base_branch_source>)".
