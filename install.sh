#!/usr/bin/env bash
# Installs the PR agent: config, systemd user timer, and (on Omarchy) the bar widget.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
PLUGIN_ID="vigilant-octo-triage.widget"

for cmd in gh jq claude; do
  command -v "$cmd" >/dev/null || { echo "Missing dependency: $cmd" >&2; exit 1; }
done
gh auth status >/dev/null 2>&1 || { echo "Run 'gh auth login' first." >&2; exit 1; }

[[ -f "$DIR/config" ]] || { cp "$DIR/config.example" "$DIR/config"; echo "Created $DIR/config (edit it to change user, model, budget)."; }

UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
mkdir -p "$UNIT_DIR"
sed "s|@AGENT_DIR@|$DIR|" "$DIR/systemd/pr-agent.service" > "$UNIT_DIR/pr-agent.service"
cp "$DIR/systemd/pr-agent.timer" "$UNIT_DIR/pr-agent.timer"
systemctl --user daemon-reload
systemctl --user enable --now pr-agent.timer
echo "Timer enabled: $(systemctl --user show pr-agent.timer -p NextElapseUSecRealtime --value)"

if command -v omarchy >/dev/null; then
  PLUGINS="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins"
  mkdir -p "$PLUGINS"
  # Omarchy doesn't allow symlinked plugins, so copy (re-run after updating the repo).
  rm -rf "${PLUGINS:?}/$PLUGIN_ID"
  cp -r "$DIR/omarchy-plugin" "$PLUGINS/$PLUGIN_ID"
  [[ "$DIR" == "$HOME/pr-agent" ]] || echo "Note: the widget reads ~/pr-agent/status.json; set PR_AGENT_DIR=$DIR in the shell's environment or clone to ~/pr-agent."
  omarchy bar put "$PLUGIN_ID" --section right || true
  omarchy restart shell >/dev/null 2>&1 || true
  echo "Bar widget installed."
fi

echo "Running the agent once now..."
"$DIR/run.sh" --force
