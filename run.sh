#!/usr/bin/env bash
# PR summary agent: fetch open PRs, summarize with Claude, save report + notify.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
REPORTS="$DIR/reports"
STATE="$DIR/.last-hash"
USAGE_LOG="$DIR/usage.jsonl"
source "$DIR/lib.sh"
[[ -n "$GITHUB_USER" ]] || { echo "Set GITHUB_USER in $DIR/config or run 'gh auth login'." >&2; exit 1; }
mkdir -p "$REPORTS"

log_usage() { # $1 = JSON object
  printf '%s\n' "$1" >> "$USAGE_LOG"
}

# Always refresh status.json for the bar widget, recording failures too.
on_exit() {
  local rc=$?
  if (( rc != 0 )); then date -Iseconds > "$DIR/.last-error"; echo "exit $rc" >> "$DIR/.last-error"
  else rm -f "$DIR/.last-error"; fi
  "$DIR/status.sh" >/dev/null 2>&1 || true
}
trap on_exit EXIT

DATA="$("$DIR/fetch-prs.sh" "$GITHUB_USER")"
date -Iseconds > "$DIR/.last-check"

# Precompute facts so the model doesn't have to count or do date math.
ENRICHED="$(printf '%s' "$DATA" | jq --arg now "$(date -u +%s)" '
  def days(t): (($now|tonumber) - (t|fromdateiso8601)) / 86400 | floor;
  map(.prs |= map(. + {daysSinceUpdate: days(.updatedAt), ageDays: days(.createdAt),
                       isBot: (.author|test("renovate|dependabot|bot";"i"))}))
  | {stats: {repos: length, openPRs: ([.[].prs[]]|length),
             botPRs: ([.[].prs[]|select(.isBot)]|length),
             failingCI: ([.[].prs[]|select(.ci=="FAILURE" or .ci=="ERROR")]|length),
             conflicting: ([.[].prs[]|select(.mergeable=="CONFLICTING")]|length),
             stale14d: ([.[].prs[]|select(.daysSinceUpdate>=14)]|length)},
     repos: .}')"
printf '%s\n' "$ENRICHED" > "$DIR/data.json"

# Hash ignores nothing time-relative except what GitHub returns; skip if unchanged.
HASH="$(printf '%s' "$DATA" | sha256sum | cut -d' ' -f1)"
if [[ "${1:-}" != "--force" && -f "$STATE" && "$(cat "$STATE")" == "$HASH" ]]; then
  echo "No PR changes since last run; skipping."
  log_usage "$(jq -cn --arg ts "$(date -Iseconds)" '{ts:$ts, skipped:true, cost_usd:0}')"
  exit 0
fi


PREV=""
[[ -f "$REPORTS/latest.md" ]] && PREV="$(cat "$REPORTS/latest.md")"
NOW="$(date '+%Y-%m-%d %H:%M')"
OUT="$REPORTS/$(date '+%Y-%m-%d_%H%M').md"

PROMPT="You are a PR triage assistant for the GitHub user $GITHUB_USER, who owns all these repositories.
Current time: $NOW.

Below is JSON of every open pull request across their repos, followed by the previous report (if any).
Write a concise markdown report with these sections:

1. **TL;DR** — 1-3 sentences on the overall situation.
2. **Needs your action** — PRs that are ready to merge, have failing CI (ci=FAILURE/ERROR), merge conflicts (mergeable=CONFLICTING), or changes requested. One line each: repo#number, title, why, link.
3. **Stale** — PRs with no update for 14+ days; suggest merge/close.
4. **Bots & dependency updates** — group dependabot/renovate PRs per repo briefly.
5. **Changes since last report** — new, closed/merged (in previous report but gone now), or changed status. Skip if no previous report.
6. **Per-repo overview** — compact table: repo | open PRs | notes.

Be terse. Do not invent data. Use the precomputed \"stats\" and \"daysSinceUpdate\" fields verbatim — never recount. Stale means daysSinceUpdate >= 14. Start your output with exactly one line of the form \"HEADLINE: <plain text, max 100 chars>\" for a desktop notification, then the report starting directly with the TL;DR section (no title heading).

=== OPEN PRS (JSON) ===
$ENRICHED

=== PREVIOUS REPORT ===
${PREV:-(none)}"

RAW="$(printf '%s' "$PROMPT" | claude -p --model "$MODEL" --tools "" --no-session-persistence --output-format json)"
if [[ "$(jq -r '.is_error' <<<"$RAW")" == "true" ]]; then
  echo "Claude returned an error: $(jq -r '.result' <<<"$RAW")" >&2
  exit 1
fi
RESULT="$(jq -r '.result' <<<"$RAW")"

# --- usage tracking ---
log_usage "$(jq -c --arg ts "$(date -Iseconds)" --argjson prs "$(jq '.stats.openPRs' <<<"$ENRICHED")" '{
  ts: $ts, skipped: false, cost_usd: .total_cost_usd, duration_ms,
  model: (.modelUsage | keys | join(",")),
  input_tokens: .usage.input_tokens,
  cache_read_tokens: .usage.cache_read_input_tokens,
  cache_write_tokens: .usage.cache_creation_input_tokens,
  output_tokens: .usage.output_tokens,
  prs: $prs }' <<<"$RAW")"
RUN_COST="$(jq -r '.total_cost_usd' <<<"$RAW")"
MONTH_COST="$(jq -rs --arg m "$(date +%Y-%m)" '[.[] | select(.ts | startswith($m)) | .cost_usd] | add // 0' "$USAGE_LOG")"
PCT="$(awk -v c="$MONTH_COST" -v b="$MONTHLY_BUDGET_USD" 'BEGIN{printf "%d", (b>0 ? c/b*100 : 0)}')"

HEADLINE="$(printf '%s\n' "$RESULT" | sed -n 's/^HEADLINE: *//p' | head -n1)"
{ echo "# PR report — $NOW"; echo; printf '%s\n' "$RESULT" | grep -v '^HEADLINE:' | sed '/./,$!d'
  echo; echo "---"
  printf '_This run: $%.4f · Month to date: $%.2f of $%s budget (%s%%)_\n' "$RUN_COST" "$MONTH_COST" "$MONTHLY_BUDGET_USD" "$PCT"
} > "$OUT"
ln -sf "$(basename "$OUT")" "$REPORTS/latest.md"
echo "$HASH" > "$STATE"
printf '%s\n' "$HEADLINE" > "$DIR/.headline"

# Keep last 100 reports
ls -1t "$REPORTS"/20*.md 2>/dev/null | tail -n +101 | xargs -r rm --

notify-send -a "PR Agent" "GitHub PRs" "$HEADLINE" 2>/dev/null || true
if (( PCT >= WARN_AT_PERCENT )); then
  notify-send -u critical -a "PR Agent" "PR Agent budget" \
    "$(printf 'Month to date $%.2f = %s%% of $%s budget' "$MONTH_COST" "$PCT" "$MONTHLY_BUDGET_USD")" 2>/dev/null || true
fi
echo "Report: $OUT"
