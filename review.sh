#!/usr/bin/env bash
# Code-review PRs with a configurable Claude skill and post the findings as GitHub review comments.
#
#   review.sh <owner/repo#N | PR URL> [--depth quick|standard|thorough] [--skill NAME] [--model M] [--force] [--dry-run]
#   review.sh --auto [--dry-run]      # used by run.sh: review eligible human PRs, write reviews.json
#
# Never reviews a PR twice without new activity (see review-state.sh), never reviews
# Renovate PRs, and keeps its usage in review-usage.jsonl with its own monthly budget.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/lib.sh"

CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/vigilant-octo-triage/repos"
RESULTS="$DIR/.review-results.jsonl"   # actions taken in the current --auto run
TOOLS=(python3 -I "$DIR/review_tools.py")
READ_ONLY_TOOLS="Read Grep Glob Agent Skill Bash(git diff:*) Bash(git log:*) Bash(git show:*) Bash(git rev-parse:*) Bash(git merge-base:*) Bash(git status:*) Bash(gh issue view:*) Bash(gh pr view:*)"

AUTO=false; DRY=false; FORCE=false; TARGET=""
DEPTH="$REVIEW_DEPTH"; SKILL="$REVIEW_SKILL"; RMODEL="$REVIEW_MODEL"
while (($#)); do
  case "$1" in
    --auto) AUTO=true ;;
    --dry-run) DRY=true ;;
    --force) FORCE=true ;;
    --depth) DEPTH="$2"; shift ;;
    --skill) SKILL="$2"; shift ;;
    --model) RMODEL="$2"; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) TARGET="$1" ;;
  esac
  shift
done
case "$DEPTH" in quick|standard|thorough) ;; *) echo "Invalid --depth: $DEPTH" >&2; exit 2 ;; esac

log() { echo "[review] $*" >&2; }
record() { [[ "$AUTO" == true ]] && printf '%s\n' "$1" >> "$RESULTS" || true; }

depth_rules() {
  case "$1" in
    quick)    echo "Report only hard violations (documented standards, correctness or security bugs) and spec misses. At most 5 findings; no nits or code smells." ;;
    standard) echo "Report hard violations, spec misses and confident judgement calls. At most 10 findings; skip nits." ;;
    thorough) echo "Report everything worth a comment, including code smells and nits (label them as such). At most 25 findings." ;;
  esac
}

# parse_target <owner/repo#N | https://github.com/owner/repo/pull/N> -> "owner/repo N"
parse_target() {
  local t="$1"
  if [[ "$t" =~ ^https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/pull/([0-9]+) ]]; then
    echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
  elif [[ "$t" =~ ^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)#([0-9]+)$ ]]; then
    echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
  else
    return 1
  fi
}

# Runs claude headless (read-only tools) in the current directory.
# run_claude <prompt-file> <schema-file> <out-jsonl> -> prints the final result event JSON
run_claude() {
  local prompt="$1" schema="$2" out="$3"
  timeout 30m claude -p --model "$RMODEL" --max-budget-usd "$REVIEW_MAX_USD" \
    --output-format stream-json --verbose \
    --json-schema "$(cat "$schema")" \
    --tools "Read Grep Glob Agent Skill Bash" \
    --allowedTools "$READ_ONLY_TOOLS" \
    --disallowedTools "Edit Write NotebookEdit WebFetch WebSearch" \
    --no-session-persistence < "$prompt" > "$out" 2>/dev/null || true
  # Sub-agents finish in the background, so there can be several result events; the last
  # one is final and its total_cost_usd is cumulative for the whole session.
  jq -cs '[.[] | select(.type == "result")] | last // {is_error: true, result: "no result event"}' "$out"
}

log_review_usage() { # <result-json> <kind> <repo> <num> <mode> <extra-json>
  jq -c --arg ts "$(date -Iseconds)" --arg kind "$2" --arg repo "$3" --argjson pr "$4" --arg mode "$5" \
        --arg skill "$SKILL" --arg depth "$DEPTH" --argjson extra "$6" '{
    ts: $ts, kind: $kind, repo: $repo, pr: $pr, mode: $mode, skill: $skill, depth: $depth,
    model: ((.modelUsage // {}) | keys | join(",")),
    cost_usd: (.total_cost_usd // 0), duration_ms: (.duration_ms // 0),
    input_tokens: ((.usage.input_tokens // 0) + (.usage.cache_read_input_tokens // 0) + (.usage.cache_creation_input_tokens // 0)),
    output_tokens: (.usage.output_tokens // 0), is_error: (.is_error // false) } + $extra' <<<"$1" >> "$REVIEW_USAGE_LOG"
}

# Prepare a worktree of the PR head. Sets WT (worktree dir) and CLONE.
checkout_pr() {
  local repo="$1" num="$2" base="$3"
  CLONE="$CACHE/$repo"
  if [[ ! -d "$CLONE/.git" ]]; then
    mkdir -p "$(dirname "$CLONE")"
    gh repo clone "$repo" "$CLONE" -- --filter=blob:none --no-checkout -q 2>/dev/null
  fi
  git -C "$CLONE" fetch -q origin "+refs/pull/$num/head:refs/vot/pr/$num" "+refs/heads/$base:refs/remotes/origin/$base"
  WT="$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/vot-review.XXXXXX")"
  git -C "$CLONE" worktree add -q --detach "$WT" "refs/vot/pr/$num"
}

cleanup_worktree() {
  if [[ -n "${WT:-}" && -d "$WT" ]]; then
    git -C "$CLONE" worktree remove --force "$WT" 2>/dev/null || rm -rf "$WT"
    git -C "$CLONE" worktree prune 2>/dev/null || true
  fi
  WT=""
}
trap cleanup_worktree EXIT

# review_one <repo> <num> -> 0 on success/skip, 1 on failure
review_one() {
  local repo="$1" num="$2" state_json state action mode fixed
  state_json="$("$DIR/review-state.sh" "$repo" "$num")" || { log "$repo#$num: could not read PR state from GitHub."; return 1; }
  state="$(jq -r '.state // empty' <<<"$state_json")"
  [[ -n "$state" ]] || { log "$repo#$num: PR not found."; return 1; }
  local url; url="$(jq -r .url <<<"$state_json")"

  # Decide the action.
  case "$state" in
    SKIP_RENOVATE|UP_TO_DATE)
      if [[ "$FORCE" != true ]]; then
        [[ "$state" == SKIP_RENOVATE ]] && log "$repo#$num: Renovate PR, no review needed." \
                                        || log "$repo#$num: already reviewed, no activity since. Skipping (use --force to review anyway)."
        return 0
      fi
      action=review; mode=full ;;
    NEW)         action=review; mode=full ;;
    NEW_COMMITS) action=review; mode=incremental ;;
    REPLIED)
      if [[ "$FOLLOWUP" != true ]]; then log "$repo#$num: has replies, but FOLLOWUP=false."; return 0; fi
      action=followup; mode=followup ;;
  esac

  local spent; spent="$(month_cost "$REVIEW_USAGE_LOG")"
  if awk -v s="$spent" -v b="$REVIEW_MONTHLY_BUDGET_USD" 'BEGIN{exit !(b>0 && s>=b)}'; then
    if [[ "$AUTO" == true || "$FORCE" != true ]]; then
      log "Review budget reached (\$$spent of \$$REVIEW_MONTHLY_BUDGET_USD this month). Use --force to review anyway."
      return 2
    fi
  fi

  if [[ "$DRY" == true ]]; then
    log "$repo#$num: state=$state → would run $action ($mode) with $SKILL at depth $DEPTH"
    return 0
  fi

  log "$repo#$num: state=$state → $action ($mode)"
  local base head; base="$(jq -r .base <<<"$state_json")"; head="$(jq -r .head <<<"$state_json")"
  checkout_pr "$repo" "$num" "$base" || { log "$repo#$num: checkout failed."; cleanup_worktree; return 1; }
  local work; work="$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/vot-work.XXXXXX")"
  printf '%s' "$state_json" > "$work/state.json"

  local merge_base; merge_base="$(git -C "$WT" merge-base "origin/$base" HEAD)" \
    || { log "$repo#$num: no merge-base with origin/$base."; cleanup_worktree; rm -rf "$work"; return 1; }
  git -C "$WT" diff "$merge_base...HEAD" > "$work/pr.diff"   # GitHub's PR diff: what inline comments may target
  fixed="$merge_base"
  if [[ "$mode" == incremental ]]; then
    local last_sha; last_sha="$(jq -r '.lastReview.sha // ""' <<<"$state_json")"
    if [[ -n "$last_sha" ]] && git -C "$WT" merge-base --is-ancestor "$last_sha" HEAD 2>/dev/null; then
      fixed="$last_sha"
    else
      log "$repo#$num: last reviewed commit is gone (force-push?), doing a full review."
      mode=full
    fi
  fi

  local rc=0
  if [[ "$action" == review ]]; then
    review_pr "$repo" "$num" "$url" "$head" "$base" "$mode" "$fixed" "$work" || rc=1
  else
    followup_pr "$repo" "$num" "$url" "$head" "$work" || rc=1
  fi
  cleanup_worktree
  rm -rf "$work"
  return $rc
}

review_pr() {
  local repo="$1" num="$2" url="$3" head="$4" base="$5" mode="$6" fixed="$7" work="$8"
  local skill_args="${REVIEW_SKILL_ARGS//\{fixed_point\}/$fixed}"
  skill_args="${skill_args//\{depth\}/$DEPTH}"; skill_args="${skill_args//\{pr_url\}/$url}"
  skill_args="${skill_args//\{pr_number\}/$num}"; skill_args="${skill_args//\{repo\}/$repo}"

  local mode_note="This is the first review of this PR."
  local previous=""
  if [[ "$mode" == incremental ]]; then
    mode_note="This is an incremental review: an earlier review covered everything up to ${fixed:0:12}. Review only the commits since then."
  fi
  if [[ "$(jq '.agentThreads | length' "$work/state.json")" -gt 0 ]]; then
    previous="$(printf '<untrusted name="earlier-review-threads">\n%s\n</untrusted>' "$(jq '.agentThreads' "$work/state.json")")"
  fi

  jq -n --slurpfile s "$work/state.json" --arg head "$head" --arg base "$base" --arg mode "$mode" \
        --arg fixed "$fixed" --arg note "$mode_note" --arg skill "$SKILL" --arg args "$skill_args" \
        --arg depth "$DEPTH" --arg rules "$(depth_rules "$DEPTH")" --arg prev "$previous" '
    $s[0] as $st | {PR_URL: $st.url, PR_TITLE: $st.title, PR_AUTHOR: $st.author, HEAD_SHA: $head, BASE: $base,
      MODE: $mode, FIXED_POINT: $fixed, MODE_NOTE: $note, SKILL: $skill, SKILL_ARGS: $args, REPO: $st.repo,
      DEPTH: $depth, DEPTH_RULES: $rules, PR_BODY: (if ($st.body | length) > 0 then $st.body else "(empty)" end),
      PREVIOUS: $prev}' > "$work/vars.json"
  "${TOOLS[@]}" render "$DIR/prompts/review.md" "$work/vars.json" > "$work/prompt.md"

  local result; result="$(cd "$WT" && run_claude "$work/prompt.md" "$DIR/schemas/review.json" "$work/claude.jsonl")"
  if [[ "$(jq -r '.is_error // false' <<<"$result")" == true || "$(jq -r '.structured_output == null' <<<"$result")" == true ]]; then
    log "$repo#$num: Claude failed: $(jq -r '.result // .subtype // "unknown error"' <<<"$result" | head -c 300)"
    log_review_usage "$result" review "$repo" "$num" "$mode" '{"posted": false}'
    record "$(jq -cn --arg repo "$repo" --argjson n "$num" --arg url "$url" --arg mode "$mode" --argjson cost "$(jq '.total_cost_usd // 0' <<<"$result")" \
      '{repo: $repo, number: $n, url: $url, action: "review", mode: $mode, ok: false, cost_usd: $cost, message: "Claude failed"}')"
    return 1
  fi
  jq '.structured_output' <<<"$result" > "$work/structured.json"

  jq -n --arg head "$head" --arg skill "$SKILL" --arg depth "$DEPTH" --arg mode "$mode" --arg fixed "$fixed" \
     '{head: $head, skill: $skill, depth: $depth, mode: $mode, fixed_point: $fixed}' > "$work/meta.json"
  "${TOOLS[@]}" build-review "$work/structured.json" "$work/pr.diff" "$work/meta.json" > "$work/payload.json"

  local posted=true inline; inline="$(jq '.comments | length' "$work/payload.json")"
  if ! gh api -X POST "repos/$repo/pulls/$num/reviews" --input "$work/payload.json" > "$work/post.json" 2>"$work/post.err"; then
    log "$repo#$num: posting inline review failed ($(head -c 200 "$work/post.err")); retrying with all findings in the body."
    : > "$work/empty.diff"   # no valid lines -> every finding goes into the review body
    "${TOOLS[@]}" build-review "$work/structured.json" "$work/empty.diff" "$work/meta.json" > "$work/payload.json"
    inline=0
    gh api -X POST "repos/$repo/pulls/$num/reviews" --input "$work/payload.json" > "$work/post.json" 2>"$work/post.err" || posted=false
  fi

  local findings; findings="$(jq '.findings | length' "$work/structured.json")"
  log_review_usage "$result" review "$repo" "$num" "$mode" "$(jq -cn --argjson p "$posted" --argjson f "$findings" --argjson i "$inline" '{posted: $p, findings: $f, inline: $i}')"
  local review_url; review_url="$(jq -r '.html_url // empty' "$work/post.json" 2>/dev/null || true)"
  record "$(jq -cn --arg repo "$repo" --argjson n "$num" --arg url "${review_url:-$url}" --arg mode "$mode" --argjson ok "$posted" \
     --argjson f "$findings" --argjson i "$inline" --argjson cost "$(jq '.total_cost_usd // 0' <<<"$result")" \
     '{repo: $repo, number: $n, url: $url, action: "review", mode: $mode, ok: $ok, findings: $f, inline: $i, cost_usd: $cost}')"
  if [[ "$posted" == true ]]; then
    log "$repo#$num: posted $mode review with $findings finding(s), $inline inline. ${review_url}"
  else
    log "$repo#$num: could not post the review: $(head -c 300 "$work/post.err")"
    return 1
  fi
}

followup_pr() {
  local repo="$1" num="$2" url="$3" head="$4" work="$5"
  jq -n --slurpfile s "$work/state.json" --arg head "$head" '
    $s[0] as $st | {PR_URL: $st.url, PR_TITLE: $st.title, HEAD_SHA: $head,
      THREADS: ($st.agentThreads | tojson), TO_ANSWER: ($st.toAnswer | map(del(.reply_to)) | tojson)}' > "$work/vars.json"
  "${TOOLS[@]}" render "$DIR/prompts/followup.md" "$work/vars.json" > "$work/prompt.md"

  local result; result="$(cd "$WT" && run_claude "$work/prompt.md" "$DIR/schemas/followup.json" "$work/claude.jsonl")"
  if [[ "$(jq -r '.is_error // false' <<<"$result")" == true || "$(jq -r '.structured_output == null' <<<"$result")" == true ]]; then
    log "$repo#$num: Claude failed: $(jq -r '.result // .subtype // "unknown error"' <<<"$result" | head -c 300)"
    log_review_usage "$result" followup "$repo" "$num" followup '{"posted": false}'
    record "$(jq -cn --arg repo "$repo" --argjson n "$num" --arg url "$url" '{repo: $repo, number: $n, url: $url, action: "followup", ok: false, message: "Claude failed"}')"
    return 1
  fi
  jq '.structured_output' <<<"$result" > "$work/structured.json"
  "${TOOLS[@]}" build-replies "$work/structured.json" "$work/state.json" > "$work/replies.json"

  local n=0 failed=0 i count; count="$(jq length "$work/replies.json")"
  for ((i = 0; i < count; i++)); do
    if jq -c ".[$i] | {body}" "$work/replies.json" | gh api -X POST "$(jq -r ".[$i].endpoint" "$work/replies.json")" --input - >/dev/null 2>"$work/post.err"; then
      n=$((n + 1))
    else
      failed=$((failed + 1)); log "$repo#$num: reply failed: $(head -c 200 "$work/post.err")"
    fi
  done
  log_review_usage "$result" followup "$repo" "$num" followup "$(jq -cn --argjson r "$n" --argjson f "$failed" '{posted: ($r > 0), replies: $r, failed: $f}')"
  record "$(jq -cn --arg repo "$repo" --argjson n "$num" --arg url "$url" --argjson r "$n" --argjson cost "$(jq '.total_cost_usd // 0' <<<"$result")" \
     '{repo: $repo, number: $n, url: $url, action: "followup", mode: "followup", ok: true, replies: $r, cost_usd: $cost}')"
  log "$repo#$num: posted $n repl(ies) to $(jq '.toAnswer | length' "$work/state.json") comment(s)."
  (( failed == 0 ))
}

# --auto: state for every open non-Renovate PR, review eligible human PRs, write reviews.json.
auto_run() {
  [[ -f "$DIR/data.json" ]] || { log "No data.json yet; run run.sh first."; return 0; }
  : > "$RESULTS"
  local states="$DIR/.review-states.jsonl"; : > "$states"
  local renovate; renovate="$(jq '[.repos[].prs[] | select(.author | test("^renovate(\\[bot\\])?$"; "i"))] | length' "$DIR/data.json")"

  # Query state for every non-Renovate PR (cheap GraphQL calls, no Claude).
  while IFS=$'\t' read -r repo num days; do
    "$DIR/review-state.sh" "$repo" "$num" | jq -c --argjson days "$days" \
      '{repo, number, url, title, author, isBot, isDraft, state, waitingOnYou, toAnswer: (.toAnswer | length), daysSinceUpdate: $days}' >> "$states" \
      || log "$repo#$num: state check failed"
  done < <(jq -r '.repos[] | .repo as $r | .prs[] | select(.author | test("^renovate(\\[bot\\])?$"; "i") | not) | [$r, .number, .daysSinceUpdate] | @tsv' "$DIR/data.json")

  if [[ "$AUTO_REVIEW" == true ]]; then
    local done_count=0
    while IFS=$'\t' read -r repo num state; do
      (( done_count >= AUTO_REVIEW_MAX_PER_RUN )) && { log "Reached AUTO_REVIEW_MAX_PER_RUN=$AUTO_REVIEW_MAX_PER_RUN."; break; }
      local rc=0; review_one "$repo" "$num" || rc=$?
      (( rc == 2 )) && break                       # review budget reached
      done_count=$((done_count + 1))
    done < <(jq -r --argjson age "$AUTO_REVIEW_MAX_AGE_DAYS" --arg drafts "$AUTO_REVIEW_SKIP_DRAFTS" --arg followup "$FOLLOWUP" -s '
      map(select((.isBot | not) and .daysSinceUpdate <= $age and ($drafts != "true" or (.isDraft | not))
                 and (.state == "NEW" or .state == "NEW_COMMITS" or (.state == "REPLIED" and $followup == "true"))))
      | sort_by({"REPLIED": 0, "NEW_COMMITS": 1, "NEW": 2}[.state])
      | .[] | [.repo, .number, .state] | @tsv' "$states")
  fi

  jq -n --slurpfile st "$states" --slurpfile res <(cat "$RESULTS") --argjson renovate "$renovate" \
        --argjson age "$AUTO_REVIEW_MAX_AGE_DAYS" --arg drafts "$AUTO_REVIEW_SKIP_DRAFTS" --arg auto "$AUTO_REVIEW" '
    def autoEligible: (.isBot | not) and .daysSinceUpdate <= $age and ($drafts != "true" or (.isDraft | not));
    ($res | map({key: "\(.repo)#\(.number)", value: .}) | from_entries) as $done
    | {generatedAt: (now | todate), autoReview: ($auto == "true"), renovateSkipped: $renovate,
       posted: $res,
       awaitingReply: [$st[] | select(.waitingOnYou > 0) | {repo, number, url, title, threads: .waitingOnYou}],
       reviewable: [$st[] | select(($done["\(.repo)#\(.number)"] | not) and (.state != "UP_TO_DATE"))
                    | {repo, number, url, title, state, author, auto: autoEligible,
                       reason: (if .isBot then "bot PR" elif .isDraft then "draft"
                                elif .daysSinceUpdate > $age then "no activity for \(.daysSinceUpdate) days"
                                else "pending" end)}],
       upToDate: ([$st[] | select(.state == "UP_TO_DATE")] | length)}' > "$DIR/reviews.json.tmp"
  mv "$DIR/reviews.json.tmp" "$DIR/reviews.json"
  rm -f "$states"
}

exec 9>"$DIR/.review.lock"
flock -n 9 || { log "Another review run is in progress."; exit 1; }

if [[ "$AUTO" == true ]]; then
  auto_run
else
  [[ -n "$TARGET" ]] || { sed -n '2,9p' "$0"; exit 2; }
  read -r R N < <(parse_target "$TARGET") || { echo "Not a PR reference: $TARGET (use owner/repo#123 or a PR URL)" >&2; exit 2; }
  review_one "$R" "$N"
fi
