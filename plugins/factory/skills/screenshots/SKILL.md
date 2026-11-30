---
name: screenshots
description: Internal Factory reference for capturing before/after screenshots - drivers per platform (web, mobile, desktop, CLI), prerequisite checks, capture commands, manifest format and the screenshots setup questions. Loaded by the factory-screenshotter agent, the factory orchestrator and /factory:setup; not for direct use.
user-invocable: false
---

# Screenshots reference

## Config

```yaml
screenshots:
  enabled: true
  platform: web            # web | mobile | desktop | cli
  driver: playwright       # see the driver table
  output_dir: "~/Ticket/{ticket}"
  before: auto             # auto | always | never
  start: "npm run dev"     # optional
  ready: "http://localhost:3000"   # optional URL, port or command
  base_url: "http://localhost:3000" # web only
  viewport: { width: 1440, height: 900 }  # web only, optional
  targets:
    - { name: home, path: "/" }
  custom_command: ""       # driver custom: uses {out} and {target}
```

| Platform | Drivers | Target fields |
|---|---|---|
| web | `playwright`, `chrome-mcp`, `chrome-cdp`, `custom` | `name`, `path` (appended to `base_url`) |
| mobile | `maestro`, `simctl`, `adb`, `custom` | `name`, `app_id` (bundle id / package), optional `url` (deep link), optional `flow` (maestro flow to run first) |
| desktop | `playwright-electron`, `screencapture`, `custom` | `name`, optional `main` (electron entry, default `.`), `window_id`, `command` (brings the window up) |
| cli | `vhs`, `freeze`, `custom` | `name`, `command` |

Defaults: `output_dir: "~/Ticket/{ticket}"`, `before: auto`, `viewport: 1440x900`, `ready` = `base_url` on web.

`environment: <name>` (optional) names an entry of the top-level `environments`; the orchestrator then takes `base_url`, `ready`, `start` and `login` from it and passes the merged excerpt. Without `environments`, the block's own `base_url` / `start` / `ready` apply.

## Remote environments

When the prompt says the environment is remote:
- Never run `start`, never stop or restart anything, never install dependencies. Only poll `ready` (default `base_url`); no answer within the timeout: `unavailable`.
- Before = the environment as it is before the change; after = after the change was applied there. Ref in the manifest is `<environment>[/<client>]` and the sha `remote`.
- `login: user-session`: only `chrome-mcp` / `chrome-cdp` capture, through the user's own session; with any other driver mark every target `skipped: requires login`.
- Read-only: never click anything that submits or changes data.

## Capture rules

- Targets = config `targets` first, then the ones listed in plan.md "UI impact", deduped by name, in that order. Same list and order in both modes.
- File name: `<NN>-<target-name>.png` (`NN` = two-digit position, name in kebab-case). Before and after use the same names so they pair: `<output_dir>/before/01-home.png` ↔ `<output_dir>/after/01-home.png`.
- Never put secrets, tokens or credentials in URLs, commands, file names or the manifest. A target behind login: only `chrome-mcp` / `chrome-cdp` (the user's own session) can capture it; otherwise mark it `skipped: requires login`.
- One failed target never aborts the rest. Retry a failed capture once, then record the error.
- Never install anything globally. Missing CLI tool: report it with the install hint (`brew install <tool>`) and mark the run `unavailable`. Exceptions: `npx -y` downloads, Playwright browsers and temp-dir `npm i` named below.
- Temporary files go in `<output_dir>/.tmp/`; delete it at the end.
- Stop every process you started, even on failure.

## App lifecycle

1. If `ready` already responds before you start anything, do not run `start`; capture, and add the note "captured from an app that was already running; may not reflect <ref>".
2. `start`: run it from the capture root in the background (Bash `run_in_background`), keep its task id / PID, log to `<output_dir>/.tmp/start-<mode>.log`.
3. `ready`: URL -> poll `curl -sf -o /dev/null <url>` every 2 s; port -> `nc -z localhost <port>`; anything else -> a command that must exit 0. Timeout 120 s, then status `unavailable` with the last 20 log lines.
4. After capturing: stop the task (TaskStop) or `kill` the PID and its process group. Confirm the port is free.

## Drivers

Placeholders: `<out>` absolute PNG path, `<url>` = `base_url` + target `path`, `W`/`H` viewport.

### web

- **playwright**. Check: `npx --version`. Capture: `npx -y playwright@latest screenshot --viewport-size=W,H --full-page --wait-for-timeout=1000 <url> <out>`. If it reports a missing browser, run `npx -y playwright@latest install chromium` once and retry. Adds nothing to the repo.
- **chrome-mcp**. Check: the `mcp__claude-in-chrome__*` tools are available (load them with ToolSearch). Absent: `unavailable: Claude in Chrome not connected`. Capture: open a new tab, navigate to `<url>`, resize to W,H if supported, wait for load, take the screenshot and save it to `<out>`. Close only the tab you opened.
- **chrome-cdp**. Check: `curl -s localhost:9222/json/version` (port from target or config `cdp_port`, default 9222). If it answers: `npm i --silent --prefix "$TMPDIR/factory-pw" playwright-core`, then
  `NODE_PATH="$TMPDIR/factory-pw/node_modules" node -e "const {chromium}=require('playwright-core');(async()=>{const b=await chromium.connectOverCDP('http://localhost:9222');const c=b.contexts()[0]||await b.newContext();const p=await c.newPage();await p.setViewportSize({width:W,height:H});await p.goto('<url>',{waitUntil:'networkidle'});await p.screenshot({path:'<out>',fullPage:true});await p.close();process.exit(0)})().catch(e=>{console.error(e);process.exit(1)})"`
  Never close the user's browser. No debugging port: fall back to headless Chrome, `"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --screenshot=<out> --window-size=W,H <url>` (Linux: `google-chrome`).

### mobile

- **maestro**. Check: `maestro --version` and a booted simulator/emulator. Per target write `<output_dir>/.tmp/<NN>-<name>.yaml`:
  ```yaml
  appId: <app_id>
  ---
  - launchApp
  - runFlow: <absolute flow path>   # only if the target has flow
  - openLink: <url>                 # only if the target has url
  - takeScreenshot: <out without .png>
  ```
  Run `maestro test <flow file>`.
- **simctl** (macOS). Check: `xcrun simctl list devices booted` lists one device. If the target has `app_id`: `xcrun simctl launch booted <app_id>`; if it has `url`: `xcrun simctl openurl booted <url>`. Wait 3 s. Capture: `xcrun simctl io booted screenshot <out>`.
- **adb**. Check: `adb devices` lists one device. Launch: `adb shell monkey -p <app_id> 1` or, with `url`, `adb shell am start -a android.intent.action.VIEW -d <url>`. Wait 3 s. Capture: `adb exec-out screencap -p > <out>`.

### desktop

- **playwright-electron**. Check: `<capture root>/node_modules/electron` exists. `npm i --silent --prefix "$TMPDIR/factory-pw" playwright`, then from the capture root:
  `NODE_PATH="$TMPDIR/factory-pw/node_modules" node -e "const {_electron}=require('playwright');(async()=>{const app=await _electron.launch({args:['<main>'],cwd:process.cwd(),executablePath:require(process.cwd()+'/node_modules/electron')});const w=await app.firstWindow();await w.waitForLoadState();await w.screenshot({path:'<out>'});await app.close()})().catch(e=>{console.error(e);process.exit(1)})"`
- **screencapture** (macOS). Run the target `command` first if given, wait 3 s. With `window_id`: `screencapture -x -o -l <window_id> <out>`; without: `screencapture -x <out>` (full screen). Needs the Screen Recording permission; a black or empty image means it is missing - report it.

### cli

- **vhs**. Check: `vhs --version` (hint `brew install vhs`). Write `<output_dir>/.tmp/<NN>-<name>.tape`:
  ```
  Output <output_dir>/.tmp/<NN>-<name>.gif
  Set Width 1200
  Set Height 600
  Type "<command>"
  Enter
  Sleep 2s
  Screenshot <out>
  ```
  Run `vhs <tape>` from the capture root.
- **freeze**. Check: `freeze --version` (hint `brew install charmbracelet/tap/freeze`). Capture: `freeze --execute "<command>" -o <out>` from the capture root.

### any

- **custom**. Run `custom_command` from the capture root with `{out}` -> `<out>` and `{target}` -> the target's `path` / `command` / `url` (else its name), both shell-quoted. Exit 0 and a non-empty `<out>` = success.

## Manifest: `<output_dir>/screenshots.md`

Create it on the first run; on later runs update only your mode's lines and column.

```markdown
# Screenshots: <ticket>
Driver: <platform>/<driver>
Before: <ref> @ <short sha> - <YYYY-MM-DD HH:MM> - <done | partial | unavailable | not run>
After: <ref> @ <short sha> - <YYYY-MM-DD HH:MM> - <done | partial | unavailable | not run>

| # | Target | Before | After |
|---|---|---|---|
| 01 | home | [before/01-home.png](before/01-home.png) | [after/01-home.png](after/01-home.png) |

## Notes
- <failures, skipped targets, warnings; one line each>
```

Cells hold relative paths only, or `failed: <short reason>` / `skipped: <reason>` / `-` (mode not run).

## Setup questions

Used by the orchestrator (first run without a `screenshots` block) and `/factory:setup`. Spanish, one question at a time. AskUserQuestion for closed options (max 4 per question), free text otherwise. Pre-fill detected defaults when known.

1. "¿Querés activar capturas de pantalla antes/después del cambio?" - Sí / No / Preguntar después.
   - No -> write `screenshots: { enabled: false }`. Preguntar después -> write nothing. Both end here.
2. "¿Qué tipo de app es?" - Web / Móvil / Escritorio / CLI.
3. "¿Con qué herramienta capturamos?" (options by platform; "Otro (comando propio)" = `custom`):
   - Web: "Playwright" (headless, no agrega nada al repo) / "Chrome MCP" (Claude in Chrome, usa tu sesión) / "Chrome directo (CDP)" (Chrome abierto con --remote-debugging-port) / "Otro (comando propio)".
   - Móvil: "Maestro" (flujos en simulador o emulador) / "Simulador iOS (simctl)" / "Android (adb)" / "Otro (comando propio)".
   - Escritorio: "Electron (Playwright)" / "macOS screencapture" (ventana o pantalla completa) / "Otro (comando propio)".
   - CLI: "VHS" (graba una sesión de terminal) / "Freeze" (imagen de la salida de un comando) / "Otro (comando propio)".
4. Only for custom: "Comando de captura. Usá {out} para la ruta del PNG y {target} para la pantalla."
5. "Comando para levantar la app (vacío si no hace falta):" -> `start`. Skip on web when the config has `environments` (they own `start`).
6. Web with `environments` in the config: "¿Qué entorno usamos por defecto para las capturas?" (environment names) -> `environment`; skip `base_url`. Web without them: "URL base de la app:" (default `http://localhost:3000`) -> `base_url`, and `ready` = same URL. Other platforms with `start`: "¿Qué esperamos antes de capturar? (URL, puerto o comando; vacío = nada)" -> `ready`.
7. "¿Qué pantallas capturamos siempre? Una por línea: `nombre ruta` (web), `nombre app_id [deep link]` (móvil), `nombre comando` (CLI/escritorio). Vacío = solo las que indique el plan." -> `targets`.

Write the block with `enabled: true`, the answers, `output_dir: "~/Ticket/{ticket}"` and `before: auto`. Append it to `.claude/factory.yml` without touching other keys, then tell the user in one Spanish line what was added and where captures will go.
