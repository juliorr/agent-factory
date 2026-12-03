---
name: setup
description: Configure the Factory pipeline for the current repo - detects defaults, asks the missing settings one question at a time and writes .claude/factory.yml. Use when the user types /factory:setup.
disable-model-invocation: true
---

# Factory setup

You run in the main thread and write exactly one repo file: `<root>/.claude/factory.yml` (the optional Agent Flow install in step 2.10 writes only under `~/.config/herdr-app/`). Talk to the user in Spanish; the file is in English.

## Rules

- One question at a time. AskUserQuestion when the options are closed (max 4 options), free text otherwise. Wait for each answer.
- Detect first, then ask with the detected value as the default ("Detecté X. ¿Lo usamos?").
- Never write tracker ids (board, item, column, issue ids), tokens or secrets. Boards go by name (monday) or project key (Jira).
- Never edit any gitignore, CLAUDE.md or other repo file.

## 1. Detect

1. Root: `git rev-parse --show-toplevel`. Not a git repo: stop.
2. Existing `<root>/.claude/factory.yml`: ask "Ya existe .claude/factory.yml. ¿Qué hacemos?" - "Completar lo que falta" (ask only missing keys, keep the rest) / "Sobrescribir" / "Cancelar".
3. Base branch: `git symbolic-ref --short refs/remotes/origin/HEAD` without `origin/`; fallback `main`. Parent-branch hints: the 10 most recent `git for-each-ref --sort=-committerdate --count=10 --format='%(refname:short)' refs/remotes/origin/feature/` (without `origin/`).
4. Checks (in this order of preference, keep lint -> typecheck -> test):
   - `package.json` scripts `lint`, `typecheck` / `type-check` / `tsc`, `test`, run with the lockfile's manager (`pnpm`, `yarn`, `bun`, else `npm run`).
   - `Makefile` targets `lint`, `typecheck`, `test` -> `make <target>`.
   - `pyproject.toml`: `ruff check .`, `mypy .`, `pytest` when configured there.
   - `go.mod`: `go vet ./...`, `go test ./...`. `Cargo.toml`: `cargo clippy`, `cargo test`.
5. Skills: names under `<root>/.claude/skills/*/SKILL.md`, then installed plugin and user skills from your skill list. Repo skills first.
6. EGM: whether `egm:*` agent types appear in your Agent tool's list.
7. Herdr: whether `herdr-app` is on PATH or `~/.config/herdr-app/` exists, and whether `~/.config/herdr-app/mods/agent-flow/` is already installed.
8. App type (for screenshot defaults):

| Signal | Platform / driver | Defaults |
|---|---|---|
| `next`, `vite`, `react-scripts`, `astro`, `nuxt`, `@angular/core`, `@sveltejs/kit` in package.json | web / playwright | `start` = dev script; `base_url` = framework port (next/CRA 3000, vite 5173, astro 4321, angular 4200) |
| `expo` or `react-native` | mobile / maestro if `maestro` is on PATH or `.maestro/` exists, else simctl (macOS) or adb | `app_id` from app.json / app.config (`ios.bundleIdentifier`, `android.package`) |
| `pubspec.yaml` with flutter | mobile / simctl or adb | - |
| `electron` | desktop / playwright-electron | `main` from package.json |
| `src-tauri/` | desktop / screencapture | `start` = tauri dev script |
| package.json `bin`, Cargo `[[bin]]`, `cmd/` in Go, `[project.scripts]` | cli / freeze if installed, else vhs | `command` = the binary with `--help` |

## 2. Ask (skip keys already present when completing)

1. "¿Qué tracker usa este repo?" - monday / Jira.
2. Board: monday "Nombre del board (`Workspace / Board` o solo `Board`):"; Jira "Clave del proyecto (ej. ABC):".
3. "Estados para en progreso y en revisión (separados por coma)." Defaults: monday `Working on it, In review`; Jira `In Progress, In Review`.
3b. "¿Asignarte la story automáticamente cuando el factory la mueve a en progreso?" - Sí / No -> `assignment.assign_on_start`. monday only, when the board has several people columns: "¿Qué columna de personas indica el responsable?" (options: the column names) -> `assignment.people_column`. Say that a story assigned to someone else always asks for confirmation, and that confirming moves it and assigns it to you.
3c. "¿Qué campo tiene la estimación High Level (HL) de una story? Ej. `Total HL`, `Original estimate`, `Story points`. Vacío = ninguno." -> `estimate.field`. When set: "¿En qué unidad?" - horas / días / puntos -> `estimate.unit` (`tolerance` stays at the default 25 unless the user asks).
3d. "¿Qué tiene que cumplir una story para empezarla?" (multiSelect) - "Tener estimación" (only when `estimate.field` is set -> `field: <estimate.field>`) / "Criterios de aceptación" (-> `section: "Acceptance criteria"`) / "Sin bloqueos abiertos" (Jira: ask the link type, default `is blocked by`; monday: `dependency`) / "Estar en un estado" (ask the status names, comma-separated -> `status_in`). None selected: no `start_requirements`. Otherwise: "Si no cumple, ¿qué hacemos?" - "Preguntarme" (`ask`) / "Detener" (`stop`) / "Solo avisar" (`warn`).
4. "Rama base detectada: <branch>. ¿La usamos?" - Sí / Otra (free text).
4b. "¿Algún epic o historia padre usa otra rama base? Formato `CLAVE-PADRE: rama` por línea (Jira: clave; monday: nombre del item). Vacío = ninguna." Show the parent-branch hints when there are any. -> `base_branch_by_parent`.
5. "Checks detectados: <list>. ¿Los usamos?" - Sí / Editar (free text, one command per line) / Ninguno.
6. "Skills detectadas: <list>. ¿Cuáles carga cada fase? Formato `fase: skill1, skill2` por línea (research, plan, implement, verify, review, ship). Vacío = ninguna."
7. "¿Modelos por fase?" - "Mantener defaults" / "Personalizar" (free text `fase: haiku|sonnet|opus`).
8. "¿Revisión de plan con EGM?" - full / lite / off. Default `full` when the egm agents exist, else `off` (say the plugin is missing).
8b. "¿Este repo se prueba también en entornos remotos (ej. TestA)?" - "Solo local" / "Agregar entornos remotos". Solo local: write no `environments` (screenshots keep their own `base_url`). Otherwise:
   - "Entornos remotos, uno por línea: `nombre base_url login` (login: `user-session` o `none`). Usá {client} en la URL si cambia por cliente. Nunca credenciales." Add a `local` entry from the detected `start` / `base_url` (login `none`) when the app type was detected.
   - Only when a `base_url` has `{client}`: "Clientes posibles (separados por coma):" -> `clients`.
   - "¿Notas por entorno? Formato `nombre: nota` por línea. Vacío = ninguna." -> `notes`.
9. Screenshots: run the "Setup questions" of `${CLAUDE_PLUGIN_ROOT}/skills/screenshots/SKILL.md`, pre-filling platform, driver, `start`, `base_url` and targets from the app-type detection. With `environments`, it asks the default `environment` instead of `start` / `base_url`. Keep the block in memory; do not append it separately.
10. Only when herdr was detected and Agent Flow is not installed: "Detecté herdr. ¿Instalo el mod Agent Flow para ver en vivo qué agente del factory trabaja en qué ticket y fase?" - Sí / No. On Sí, run `bash ${CLAUDE_PLUGIN_ROOT}/scripts/install-agent-flow.sh` and relay its output (it writes outside the repo: `~/.config/herdr-app/mods/agent-flow/` and the `ctrl-shift-g` binding in `keys.json`). Nothing goes into factory.yml.

## 3. Confirm and write

1. Show the final YAML in a `yaml` code block, same key order and comments style as `${CLAUDE_PLUGIN_ROOT}/templates/factory.config.yml`.
2. Ask "¿Guardamos esta configuración?" - "Guardar" / "Cambiar algo" (ask which key, re-ask only that question, show again) / "Cancelar".
3. Write `<root>/.claude/factory.yml` (create `.claude/` if needed). When completing, merge: add missing keys, never change existing ones.
4. Validate it with the orchestrator rules (section 2.3 of the factory skill). Report problems instead of guessing.
5. Run `git check-ignore -q .factory/`. If not ignored, remind: add `.factory/` to `~/.config/git/ignore`.
6. Finish with one Spanish line: the file path and "Listo. Corré /factory:factory <ticket>."
