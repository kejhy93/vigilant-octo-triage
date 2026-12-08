#!/usr/bin/env bash
# Build status.json (consumed by the Omarchy bar widget) from data.json, reviews.json
# and the two separate usage logs (PR checks: usage.jsonl, PR reviews: review-usage.jsonl).
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/lib.sh"
[[ -f "$DIR/data.json" ]] || exit 0
touch "$CHECK_USAGE_LOG" "$REVIEW_USAGE_LOG"

NEXT="$(systemctl --user show pr-agent.timer -p NextElapseUSecRealtime --value 2>/dev/null || true)"
NEXT_ISO="$( [[ -n "$NEXT" && "$NEXT" != "n/a" ]] && date -d "$NEXT" -Iseconds 2>/dev/null || echo "")"
REVIEWS_JSON="$DIR/reviews.json"; [[ -f "$REVIEWS_JSON" ]] || REVIEWS_JSON=/dev/null

jq -n \
  --slurpfile data "$DIR/data.json" \
  --slurpfile checks <(cat "$CHECK_USAGE_LOG") \
  --slurpfile reviewUsage <(cat "$REVIEW_USAGE_LOG") \
  --slurpfile reviews <(cat "$REVIEWS_JSON") \
  --arg month "$(date +%Y-%m)" \
  --arg headline "$(cat "$DIR/.headline" 2>/dev/null || true)" \
  --arg lastCheck "$(cat "$DIR/.last-check" 2>/dev/null || true)" \
  --arg lastError "$(cat "$DIR/.last-error" 2>/dev/null | tr '\n' ' ' || true)" \
  --arg nextRun "$NEXT_ISO" \
  --arg report "$(readlink -f "$DIR/reports/latest.md" 2>/dev/null || true)" \
  --argjson budget "$MONTHLY_BUDGET_USD" --argjson reviewBudget "$REVIEW_MONTHLY_BUDGET_USD" \
  --argjson warnAt "$WARN_AT_PERCENT" '
  def summarize($log; $budget):
    ($log | map(select(.ts | startswith($month)))) as $mu
    | ($mu | map(.cost_usd // 0) | add // 0) as $mtd
    | { monthCost: $mtd, budget: $budget, warnAt: $warnAt,
        percent: (if $budget > 0 then ($mtd / $budget * 100) else 0 end),
        allTimeCost: ($log | map(.cost_usd // 0) | add // 0) };
  $data[0] as $d
  | ($reviews[0] // {}) as $rv
  | [$d.repos[] as $r | $r.prs[] | . + {repo: ($r.repo | split("/")[1])}] as $prs
  | ($checks | map(select(.skipped | not))) as $checkCalls
  | ($reviewUsage | map(select(.ts | startswith($month)))) as $rmu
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
        checks: (summarize($checks; $budget) + {
          monthCalls: ($checks | map(select((.ts | startswith($month)) and (.skipped | not))) | length),
          monthRuns: ($checks | map(select(.ts | startswith($month))) | length),
          lastCall: ($checkCalls | last // null | if . then {ts, cost_usd, model, output_tokens} else null end) }),
        reviews: (summarize($reviewUsage; $reviewBudget) + {
          monthReviews: ($rmu | map(select(.kind == "review")) | length),
          monthFollowups: ($rmu | map(select(.kind == "followup")) | length),
          lastCall: ($reviewUsage | last // null | if . then {ts, cost_usd, model, kind, repo, pr} else null end) })
      },
      reviews: {
        autoReview: ($rv.autoReview // false),
        updatedAt: ($rv.generatedAt // null),
        awaitingReply: (($rv.awaitingReply // []) | .[0:8] | map(. + {repo: (.repo | split("/")[1]), title: (.title[0:90])})),
        awaitingThreads: (($rv.awaitingReply // []) | map(.threads) | add // 0),
        reviewable: (($rv.reviewable // []) | length),
        upToDate: ($rv.upToDate // 0),
        renovateSkipped: ($rv.renovateSkipped // 0)
      }
    }' > "$DIR/status.json.tmp"
mv "$DIR/status.json.tmp" "$DIR/status.json"
