#!/usr/bin/env bash
# Install the Agent Flow herdr mod (https://github.com/MarcozVD/herdr-agent-flow, MIT),
# pinned to a known commit, and bind ctrl-shift-g to it. Idempotent.
# Usage: install-agent-flow.sh [--ref <commit>]
set -euo pipefail

REPO="https://github.com/MarcozVD/herdr-agent-flow"
REF="1201a7c5aeec5eb5e8a2190355da694c7de8f0d3"
KEY="ctrl-shift-g"
ACTION="mod.open:agent-flow"

if [[ "${1:-}" == "--ref" && -n "${2:-}" ]]; then REF="$2"; fi

HERDR_HOME="${HERDR_APP_HOME:-$HOME/.config/herdr-app}"
[[ -d "$HERDR_HOME" ]] || { echo "herdr-app config not found at $HERDR_HOME" >&2; exit 1; }
command -v git >/dev/null || { echo "git is required" >&2; exit 1; }
command -v node >/dev/null || { echo "node is required (Agent Flow runs on Node)" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

git -C "$tmp" init -q
git -C "$tmp" remote add origin "$REPO"
git -C "$tmp" fetch -q --depth 1 origin "$REF"
git -C "$tmp" checkout -q FETCH_HEAD

dest="$HERDR_HOME/mods/agent-flow"
mkdir -p "$HERDR_HOME/mods"
if [[ -d "$dest" ]]; then
  backup="$dest.bak.$(date +%Y%m%d%H%M%S)"
  mv "$dest" "$backup"
  echo "Previous install moved to $backup"
fi
cp -R "$tmp/mods/agent-flow" "$dest"
echo "Agent Flow installed at $dest (ref $REF)"

# Merge the key binding into keys.json, writing through a symlink if there is one.
keys="$HERDR_HOME/keys.json"
[[ -e "$keys" ]] || echo '{ "global": {} }' > "$keys"
target="$keys"
if [[ -L "$keys" ]]; then
  target="$(cd "$(dirname "$keys")" && cd "$(dirname "$(readlink "$keys")")" && pwd)/$(basename "$(readlink "$keys")")"
fi
KEYS_FILE="$target" KEY="$KEY" ACTION="$ACTION" node -e '
  const fs = require("fs");
  const f = process.env.KEYS_FILE, key = process.env.KEY, action = process.env.ACTION;
  const json = JSON.parse(fs.readFileSync(f, "utf8"));
  json.global = json.global || {};
  const current = json.global[key];
  if (current === action) { console.log("Key " + key + " already bound to " + action); process.exit(0); }
  if (current) { console.error("Key " + key + " is bound to " + current + "; left unchanged. Bind " + action + " manually."); process.exit(0); }
  json.global[key] = action;
  fs.writeFileSync(f, JSON.stringify(json, null, 2) + "\n");
  console.log("Bound " + key + " to " + action + " in " + f);
'
echo "Open it in herdr with $KEY."
