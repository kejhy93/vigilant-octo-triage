#!/usr/bin/env bash
# Show how much the PR agent has consumed. PR checks (daily summary) and PR reviews
# are stored in separate logs with separate budgets, and shown as separate tables.
#
#   ./usage.sh [--checks | --reviews] [--runs N]
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/lib.sh"

SHOW_CHECKS=true; SHOW_REVIEWS=true; RUNS=0
while (($#)); do
  case "$1" in
    --checks) SHOW_REVIEWS=false ;;
    --reviews) SHOW_CHECKS=false ;;
    --runs) RUNS="${2:-10}"; shift ;;
    -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
  esac
  shift
done

# table <title> <logfile> <budget> <checks|reviews>
table() {
  local title="$1" log="$2" budget="$3" mode="$4"
  echo "== $title =="
  if [[ ! -s "$log" ]]; then echo "No usage recorded yet."; echo; return; fi
  jq -rs --arg today "$(date +%Y-%m-%d)" --arg month "$(date +%Y-%m)" \
         --arg d7 "$(date -d '7 days ago' -Iseconds)" --arg d30 "$(date -d '30 days ago' -Iseconds)" \
         --argjson budget "$budget" --arg mode "$mode" '
    def tokens_in: (.input_tokens // 0) + (.cache_read_tokens // 0) + (.cache_write_tokens // 0);
    def calls: map(select(.skipped | not));
    def agg(name; f):
      [ .[] | select(f) ] as $r
      | ($r | calls) as $c
      | [name,
         (if $mode == "checks" then ($r | length) else ($c | map(select(.kind == "review")) | length) end),
         (if $mode == "checks" then ($c | length) else ($c | map(select(.kind == "followup")) | length) end),
         ($c | map(.cost_usd // 0) | add // 0 | . * 10000 | round / 10000),
         ($c | map(tokens_in) | add // 0),
         ($c | map(.output_tokens // 0) | add // 0)];
    (if $mode == "checks" then ["period","runs","claude_calls","cost_usd","input_tok","output_tok"]
     else ["period","reviews","followups","cost_usd","input_tok","output_tok"] end | @tsv),
    ( agg("today";        .ts | startswith($today)),
      agg("last 7 days";  .ts >= $d7),
      agg("last 30 days"; .ts >= $d30),
      agg("this month";   .ts | startswith($month)),
      agg("all time";     true) | @tsv ),
    "",
    ([ .[] | select(.ts | startswith($month)) | .cost_usd // 0 ] | add // 0) as $m
    | (calls | if $mode == "checks" then . else map(select(.kind == "review")) end) as $unit
    | ($unit | map(.cost_usd // 0) | if length > 0 then add / length else 0 end) as $avg
    | "Budget: $\($m * 100 | round / 100) of $\($budget) this month (\(if $budget > 0 then ($m / $budget * 100 | floor) else 0 end)%)",
      "Avg cost per \(if $mode == "checks" then "Claude call" else "review" end): $\($avg * 10000 | round / 10000)",
      "Projected month (at 30-day rate): $\(
         ([ .[] | select(.ts >= $d30) | .cost_usd // 0 ] | add // 0) as $c30
         | ([ .[] | .ts ] | min) as $first
         | ((now - ($first | sub("[+-][0-9]{2}:[0-9]{2}$"; "Z") | fromdateiso8601)) / 86400) as $days
         | ($c30 / ([([$days, 30] | min), 1] | max) * 30 * 100 | round / 100))"
  ' "$log" > "$DIR/.usage.tmp"
  sed '/^$/,$d' "$DIR/.usage.tmp" | column -t -s $'\t'
  sed -n '/^$/,$p' "$DIR/.usage.tmp"; rm -f "$DIR/.usage.tmp"

  if (( RUNS > 0 )); then
    echo; echo "Last $RUNS entries:"
    if [[ "$mode" == checks ]]; then
      tail -n "$RUNS" "$log" | jq -r '[.ts, (if .skipped then "skipped" else "$\(.cost_usd * 10000 | round / 10000)" end), (.output_tokens // "-"), (.duration_ms // "-")] | @tsv' \
        | column -t -N TIME,COST,OUT_TOK,MS
    else
      tail -n "$RUNS" "$log" | jq -r '[.ts, .kind, "\(.repo | split("/")[1])#\(.pr)", .mode, "$\(.cost_usd * 10000 | round / 10000)", (.findings // .replies // "-"), (if .posted then "posted" else "not posted" end)] | @tsv' \
        | column -t -N TIME,KIND,PR,MODE,COST,ITEMS,STATUS
    fi
  fi
  echo
}

[[ "$SHOW_CHECKS" == true ]] && table "PR checks (daily summary)" "$CHECK_USAGE_LOG" "$MONTHLY_BUDGET_USD" checks
[[ "$SHOW_REVIEWS" == true ]] && table "PR reviews (reviews + follow-ups)" "$REVIEW_USAGE_LOG" "$REVIEW_MONTHLY_BUDGET_USD" reviews
exit 0
