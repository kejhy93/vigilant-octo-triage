# Sourced by the other scripts: loads ./config with defaults.
GITHUB_USER=""
MODEL="haiku"
MONTHLY_BUDGET_USD=1
WARN_AT_PERCENT=80
[[ -f "$DIR/config" ]] && source "$DIR/config"
if [[ -z "$GITHUB_USER" ]]; then
  GITHUB_USER="$(gh api user --jq .login 2>/dev/null || true)"
fi
