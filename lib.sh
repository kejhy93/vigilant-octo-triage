# Sourced by the other scripts: loads ./config with defaults and shared helpers.

# --- PR check (daily summary) ---
GITHUB_USER=""
MODEL="haiku"
MONTHLY_BUDGET_USD=1
WARN_AT_PERCENT=80

# --- PR reviews ---
REVIEW_SKILL="mattpocock-skills:code-review"
REVIEW_SKILL_ARGS="{fixed_point}"
REVIEW_DEPTH="standard"
REVIEW_MODEL="sonnet"
REVIEW_MAX_USD=2
REVIEW_MONTHLY_BUDGET_USD=15
AUTO_REVIEW=true
AUTO_REVIEW_MAX_PER_RUN=3
AUTO_REVIEW_MAX_AGE_DAYS=14
AUTO_REVIEW_SKIP_DRAFTS=true
FOLLOWUP=true

[[ -f "$DIR/config" ]] && source "$DIR/config"

# Usage logs: PR checks and PR reviews are stored and budgeted separately.
CHECK_USAGE_LOG="$DIR/usage.jsonl"
REVIEW_USAGE_LOG="$DIR/review-usage.jsonl"

# Resolve the GitHub user lazily (network call) only for scripts that need it.
resolve_github_user() {
  if [[ -z "$GITHUB_USER" ]]; then
    GITHUB_USER="$(gh api user --jq .login 2>/dev/null || true)"
  fi
}

# month_cost <logfile> [YYYY-MM] -> USD spent in that month according to that log.
month_cost() {
  local log="$1" month="${2:-$(date +%Y-%m)}"
  [[ -s "$log" ]] || { echo 0; return; }
  jq -rs --arg m "$month" '[.[] | select(.ts | startswith($m)) | .cost_usd // 0] | add // 0' "$log"
}

# percent_of <amount> <budget> -> integer percent (0 if no budget).
percent_of() {
  awk -v c="$1" -v b="$2" 'BEGIN{printf "%d", (b>0 ? c/b*100 : 0)}'
}
