#!/usr/bin/env bash
# Show how much the PR agent has consumed. Usage: ./usage.sh [--runs N]
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
LOG="$DIR/usage.jsonl"
source "$DIR/lib.sh"
[[ -s "$LOG" ]] || { echo "No usage recorded yet."; exit 0; }

jq -rs --arg today "$(date +%Y-%m-%d)" --arg month "$(date +%Y-%m)" \
       --arg d7 "$(date -d '7 days ago' -Iseconds)" --arg d30 "$(date -d '30 days ago' -Iseconds)" \
       --argjson budget "$MONTHLY_BUDGET_USD" '
  def agg(name; f):
    [ .[] | select(f) ] as $r
    | [$r[] | select(.skipped|not)] as $c
    | [name, ($r|length), ($c|length),
       ($c | map(.cost_usd) | add // 0),
       ($c | map(.input_tokens + .cache_read_tokens + .cache_write_tokens) | add // 0),
       ($c | map(.output_tokens) | add // 0)];
  (["period","runs","claude_calls","cost_usd","input_tok","output_tok"] | @tsv),
  ( [ agg("today";      .ts | startswith($today)),
      agg("last 7 days"; .ts >= $d7),
      agg("last 30 days";.ts >= $d30),
      agg("this month";  .ts | startswith($month)),
      agg("all time";    true) ][]
    | .[3] |= (. * 10000 | round / 10000) | @tsv ),
  "",
  ( [ .[] | select(.ts | startswith($month)) | .cost_usd ] | add // 0 ) as $m
  | ( [ .[] | select(.skipped|not) | .cost_usd ] | if length>0 then add/length else 0 end ) as $avg
  | "Budget: $\($m*100|round/100) of $\($budget) this month (\(if $budget>0 then ($m/$budget*100|floor) else 0 end)%)",
    "Avg cost per Claude call: $\($avg*10000|round/10000)",
    "Projected month (at 30-day rate): $\(
       ([ .[] | select(.ts >= $d30) | .cost_usd ] | add // 0) as $c30
       | ( [ .[] | .ts ] | min ) as $first
       | ((now - ($first|sub("[+-][0-9]{2}:[0-9]{2}$";"Z")|fromdateiso8601)) / 86400) as $days
       | ($c30 / ([ ([$days,30]|min), 1 ] | max) * 30 * 100 | round / 100))"
' "$LOG" > "$DIR/.usage.tmp"
sed '/^$/,$d' "$DIR/.usage.tmp" | column -t -s $'\t'
sed -n '/^$/,$p' "$DIR/.usage.tmp"; rm -f "$DIR/.usage.tmp"

if [[ "${1:-}" == "--runs" ]]; then
  echo; echo "Last ${2:-10} runs:"
  tail -n "${2:-10}" "$LOG" | jq -r '[.ts, (if .skipped then "skipped" else "$\(.cost_usd*10000|round/10000)" end), (.output_tokens // "-"), (.duration_ms // "-")] | @tsv' \
    | column -t -N TIME,COST,OUT_TOK,MS
fi
