# agent-factory

A Claude Code plugin marketplace with one plugin, `factory`: a ticket-to-PR pipeline of subagents. Each phase runs in a fresh agent with the model that fits its cost and difficulty, reads only the artifacts of earlier phases, and stops at human gates.

Runs locally, started by you. Project-specific settings live in each repo's `.claude/factory.yml`; the plugin itself is generic.

## Install

```sh
claude plugin marketplace add juliorr/agent-factory
claude plugin install factory@agent-factory     # user scope: available in every repo
claude plugin update factory@agent-factory      # pick up later changes to the plugin
```

Validate after editing, from the repo root: `claude plugin validate .`.

## Per-repo setup

1. Run `/factory:setup` in the repo. It detects the base branch, checks, skills, EGM and app type, asks the rest one question at a time (in Spanish), shows the YAML and writes `.claude/factory.yml`. With an existing file it can fill only the missing keys. `/factory:factory` without a config stops and points here.
2. Reference for every key: `plugins/factory/templates/factory.config.yml`.
3. Ignore the artifacts dir globally once: add `.factory/` to `~/.config/git/ignore`.

## Usage

```
/factory:setup
/factory:factory <ticket> [--from <phase>] [--base <branch>] [--dry-run]
```

- `--dry-run`: runs through review (config-only: through the config step, nothing applied). No push, no PR, no config applied, no tracker writes. Screenshots still run (read-only on remote environments).
- `--from <phase>`: resume from artifacts in `.factory/<ticket>/`, reusing the persisted base branch. Phases: `intake`, `research`, `plan`, `plan-review`, `screenshots-before`, `implement`, `verify`, `screenshots-after`, `review`, `config`, `ship`.
- `--base <branch>`: force the base branch for this ticket (see Base branch per ticket).

## Pipeline

| # | Phase | Agent / model | Output in `.factory/<ticket>/` | Gate |
|---|---|---|---|---|
| 1 | Intake | `factory-intake` / haiku | `ticket.md`; then the main thread runs the start checks and claims the ticket: moved to in_progress and assigned to you | Ask on failed start checks; confirm if it belongs to someone else |
| 2 | Research | `factory-researcher` / sonnet, read-only | `research.md` (CodeGraph first) | - |
| 3 | Plan (Elephant) | `factory-planner` / opus, effort xhigh | `plan.md` | - |
| 3b | Goldfish review | `egm:*` agents, clean context | `plan-review.md`; planner revises once | Human approves |
| 3c | Screenshots before | `factory-screenshotter` / sonnet | `screenshots-before.md`; PNGs of the base branch | - |
| 4 | Implement | `factory-implementer` / sonnet | branch + one commit per work unit, TDD | - |
| 5 | Verify | `factory-verifier` / sonnet, no edits | `verify.md` (checks + plan coverage) | On FAIL: one fix loop, then human |
| 5b | Screenshots after | `factory-screenshotter` / sonnet | `screenshots-after.md`; PNGs of the feature branch | - |
| 6 | Review | `factory-reviewer` / opus, read-only | `review.md` | Human approves (or one correction) |
| 6b | Config | main thread (needs your session) | `config.md`; config-only and mixed only | Human approves each change |
| 7 | Ship | `factory-shipper` / haiku | push, PR via `gh`, ticket link + comment, moved to in_review (config-only: comment + move, no PR) | - |

The base branch is resolved right after intake. Gate A (plan approval) shows it with its source, the change type, the test environment and any branch the ticket text mentions.

State lives in `.factory/<ticket>/state.json` (phase, status, timestamps, base branch + source, change type, environment, client, branch, PR url, corrections used).

## Ticket ownership

Right after intake the main thread claims the ticket with the user the tracker MCP is signed in as (resolved at runtime; no names or ids in config):

```yaml
assignment:
  assign_on_start: true      # default
  # people_column: "Person"  # monday, when the board has several people columns
```

- Unassigned or already yours: moved to in_progress and, with `assign_on_start`, assigned to you.
- Assigned to someone else: it asks first. "Sí, tomarlo" moves it to in_progress and assigns it to you (always); "No, detener" stops without touching it.
- Dry run: no question, only a warning; nothing is moved or assigned. Resuming with `--from` a later phase does not claim again.

## Start requirements and estimate

Optional checks a ticket must pass before the factory starts it, run right after intake and before it is moved or assigned. Fields go by display name, so each project can point at its own field:

```yaml
start_requirements:
  on_fail: ask                       # ask | stop | warn
  checks:
    - field: "Total HL"              # must have a value
    - section: "Acceptance criteria" # ticket.md section must not be empty
    - no_open_links: "is blocked by" # Jira link type; monday: "dependency"
    - status_in: ["Ready for Dev"]
estimate:
  field: "Total HL"                  # or "Original estimate", "Story points", ...
  unit: hours                        # hours | days | points
  tolerance: 25                      # percent
```

- `ask` on a failed check: "Comentar en el ticket y detener" posts what is missing; "Arrancar igual" asks for a reason and posts "Work started without: ... Reason: ..."; "Detener" touches nothing.
- The planner estimates the work on its own and writes "Effort estimate" in `plan.md` with the drivers. Before Gate A, a plan above the ticket estimate by more than `tolerance` offers to comment the deviation on the ticket. The ship comment ends with `Estimate: ticket <x> / plan <y>`.
- Dry run: failures and deviations are shown, nothing is commented.

## Base branch per ticket

The base can depend on the ticket's epic or parent story:

```yaml
base_branch: master
base_branch_by_parent:
  DC1-11905: feature/DC1-11905-product-stand-up-commercial
```

Priority: `--base` > first match walking the parent chain upward (parent, its parent, ... epic; Jira key or monday item name) > `base_branch`. The result must exist on origin, else the run stops. It is stored in `state.json` as `base_branch` + `base_branch_source` (`flag` | `parent:<KEY>` | `default` | `gate`) and used by every later phase. A branch named in the ticket or a parent's description is shown at Gate A, never applied on its own; "Cambiar rama base" there corrects it.

## Environments

Some tickets are tested on a shared remote environment instead of locally:

```yaml
clients: [gpt, dsu]
environments:
  local: { base_url: "http://localhost:3000", start: "npm run dev", login: none }
  testa: { base_url: "https://{client}-testa.example.com", login: user-session }
screenshots:
  environment: local            # default; the plan may pick another
```

- The planner writes a "Test environment" section in `plan.md` (environment, client, why). `{client}` comes from the ticket (labels, components, summary prefix) or is asked after Gate A.
- Remote = host is not localhost. Remote environments are never started or stopped; before = their current state, after = once the change is applied there. `login: user-session` captures only through your own browser session (`chrome-mcp` / `chrome-cdp`).
- URLs only, never credentials. Without `environments`, `screenshots.base_url` works as before.

## Config-only tickets

The planner sets `Change type: code | config-only | mixed` in `plan.md` and, for config changes, lists each one exactly (environment, where, setting, before -> after).

- `config-only`: after Gate A, no implement, verify, review, branch, push or PR. The main thread shows each change and applies it only after you approve that change (or prints exact manual steps), writes `config.md`, takes the after screenshots, then comments on the ticket and moves it to in_review.
- `mixed`: the normal code pipeline, plus the same config step after Gate B and before ship.

Fixed rules: no Claude attribution in commits or PRs; never commit `CLAUDE.md`, `USER_PREFERENCES.md`, secrets or `.factory/`; never push to the base branch or merge the PR; at most one correction per gate; chat in Spanish, artifacts in English.

## Screenshots (optional)

Captures the app before and after the change. Enabled by a `screenshots` block in `.claude/factory.yml`; without the block, the first run asks (Sí / No / Preguntar después) and writes the answer.

```yaml
screenshots:
  enabled: true
  platform: web                 # web | mobile | desktop | cli
  driver: playwright            # web: playwright | chrome-mcp | chrome-cdp; mobile: maestro | simctl | adb;
                                # desktop: playwright-electron | screencapture; cli: vhs | freeze; any: custom
  output_dir: "~/Ticket/{ticket}"
  before: auto                  # auto (only when plan.md "UI impact" is yes) | always | never
  start: "npm run dev"          # optional, stopped afterwards
  ready: "http://localhost:3000"
  base_url: "http://localhost:3000"
  targets:
    - { name: home, path: "/" }
```

- Targets = config `targets` + the screens the planner lists under "UI impact" in `plan.md`.
- With an environment, it supplies `base_url`, `start`, `ready` and `login` (see Environments).
- Before captures the base branch: in place when you are on it with a clean tree, otherwise in a temporary git worktree that is removed afterwards. After captures the feature branch.
- A failed capture never fails the pipeline; the phase reports `partial` or `unavailable`.
- The PR body lists the target names only; images stay local. Gate B shows the manifest path.
- Driver details: `skills/screenshots/SKILL.md`.

Layout:

```
~/Ticket/<ticket>/
  before/01-home.png
  after/01-home.png
  screenshots.md        # driver, ref + commit per mode, target | before | after table, notes
```

## Live view in herdr (optional)

[Agent Flow](https://herdr.dev/mods/MarcozVD/herdr-agent-flow/) (MIT, by MarcozVD) draws the agents of a Claude Code session as a live diagram, including in-process subagents, with each agent's type, model and description. The orchestrator sets every phase's description to `<ticket> · <phase>`, so the diagram shows which ticket and phase each agent is on.

Install it (pinned commit; `/factory:setup` offers this when it detects herdr):

```sh
bash plugins/factory/scripts/install-agent-flow.sh            # or --ref <commit>
```

It copies the mod to `~/.config/herdr-app/mods/agent-flow/` (an existing copy is moved to a `.bak.<timestamp>` dir) and binds `ctrl-shift-g` in `keys.json` unless that key is taken. Needs Node on PATH.

## Trackers

Both adapters implement `get`, `move`, `comment`, `link_pr`, `whoami`, `assignee`, `assign`, `fields`, `open_links`. Logical states (`in_progress`, `in_review`) map to real names through `states`.

- monday (`skills/tracker-monday`): monday MCP. The board is resolved by name; ids are never written to a repo (a local-only `USER_PREFERENCES.md` may hold them).
- Jira (`skills/tracker-jira`): Atlassian MCP. `board` is the project key; moves use the transition whose target status matches.

### monday example

```yaml
tracker: monday
board: "WorkCurrent Development / Tasks"
states: { in_progress: "Working on it", in_review: "In review" }
base_branch: main
checks: ["make lint", "make typecheck", "make test"]
skills_by_phase:
  plan: [writing-plans]
  implement: [lean-code, testing-quality, writing-comments]
  ship: [writing-commits, writing-prs, writing-work-items]
models: { implement: sonnet }
egm: full
```

### Jira example

```yaml
tracker: jira
board: "ABC"
states: { in_progress: "In Progress", in_review: "Code Review" }
base_branch: develop
checks: ["npm run lint", "npm test"]
skills_by_phase: {}
models: { implement: opus }
egm: lite
```

## EGM (optional dependency)

Phase 3b uses the Goldfish reviewers from [Elephant-Goldfish Model](https://github.com/google/elephant-goldfish-model). `egm: full` runs zoom-out, comprehension, design, codebase-details and implementation-readiness in parallel; `egm: lite` runs zoom-out and implementation-readiness. The agents are called directly because the `egm-review` skill sets `disable-model-invocation: true`. Without the plugin installed, the phase is skipped with a notice. EGM reviews documents, not diffs, so code review (phase 6) stays in this plugin.

Keep it current with `claude plugin update egm@egm`.
