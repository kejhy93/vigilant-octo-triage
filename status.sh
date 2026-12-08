#!/usr/bin/env bash
# Build status.json (consumed by the Omarchy bar widget) from data.json + usage.jsonl.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/lib.sh"
[[ -f "$DIR/data.json" ]] || exit 0
touch "$DIR/usage.jsonl"

NEXT="$(systemctl --user show pr-agent.timer -p NextElapseUSecRealtime --value 2>/dev/null || true)"
NEXT_ISO="$( [[ -n "$NEXT" && "$NEXT" != "n/a" ]] && date -d "$NEXT" -Iseconds 2>/dev/null || echo "")"

jq -n \
  --slurpfile data "$DIR/data.json" \
  --slurpfile usage <(cat "$DIR/usage.jsonl") \
  --arg month "$(date +%Y-%m)" \
  --arg headline "$(cat "$DIR/.headline" 2>/dev/null || true)" \
  --arg lastCheck "$(cat "$DIR/.last-check" 2>/dev/null || true)" \
  --arg lastError "$(cat "$DIR/.last-error" 2>/dev/null | tr '\n' ' ' || true)" \
  --arg nextRun "$NEXT_ISO" \
  --arg report "$(readlink -f "$DIR/reports/latest.md" 2>/dev/null || true)" \
  --argjson budget "$MONTHLY_BUDGET_USD" --argjson warnAt "$WARN_AT_PERCENT" '
  $data[0] as $d
  | [$d.repos[] as $r | $r.prs[] | . + {repo: ($r.repo | split("/")[1])}] as $prs
  | ($usage | map(select(.ts | startswith($month)))) as $mu
  | ($usage | map(select(.skipped | not))) as $calls
  | ($mu | map(.cost_usd) | add // 0) as $mtd
  | {
      generatedAt: (now | todate),
      headline: $headline, lastCheck: $lastCheck, lastError: $lastError,
      nextRun: $nextRun, reportPath: $report,
      stats: $d.stats,
      attention: ([ $prs[]
          | (if .ci == "FAILURE" or .ci == "ERROR" then "CI failing"
             elif .mergeable == "CONFLICTING" then "Merge conflict"
             elif .reviewDecision == "CHANGES_REQUESTED" then "Changes requested"
             else empty end) as $why
          | {repo, number, title: (.title[0:90]), url, why: $why, days: .daysSinceUpdate, bot: .isBot} ]
        | sort_by(.days) | .[0:12]),
      perRepo: ([ $d.repos[] | {repo: (.repo | split("/")[1]), count: (.prs | length)} ] | sort_by(-.count) | .[0:8]),
      usage: {
        monthCost: $mtd, budget: $budget, warnAt: $warnAt,
        percent: (if $budget > 0 then ($mtd / $budget * 100) else 0 end),
        monthCalls: ($mu | map(select(.skipped | not)) | length),
        monthRuns: ($mu | length),
        allTimeCost: ($usage | map(.cost_usd) | add // 0),
        lastCall: ($calls | last // null | if . then {ts, cost_usd, model, output_tokens} else null end)
      }
    }' > "$DIR/status.json.tmp"
mv "$DIR/status.json.tmp" "$DIR/status.json"
