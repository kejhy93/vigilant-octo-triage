#!/usr/bin/env bash
# Usage: review-state.sh <owner/repo> <number>
# Prints the PR's review state as JSON. GitHub is the source of truth: reviews and
# replies posted by this tool carry hidden markers (<!-- vot:review sha=... --> on
# the review body, <!-- vot --> on every comment).
#
# state: SKIP_RENOVATE | NEW | NEW_COMMITS | REPLIED | UP_TO_DATE
set -euo pipefail
REPO="${1:?usage: review-state.sh <owner/repo> <number>}"
NUM="${2:?usage: review-state.sh <owner/repo> <number>}"
OWNER="${REPO%%/*}"; NAME="${REPO#*/}"

fetch() {
  # Tests set VOT_STATE_FIXTURE to a saved GraphQL response instead of calling GitHub.
  if [[ -n "${VOT_STATE_FIXTURE:-}" ]]; then cat "$VOT_STATE_FIXTURE"; return; fi
  gh api graphql -F owner="$OWNER" -F name="$NAME" -F num="$NUM" -f query="$QUERY"
}

QUERY='
query($owner: String!, $name: String!, $num: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $num) {
      number title url body isDraft state headRefOid baseRefName
      author { login __typename }
      reviews(last: 30) { nodes { databaseId body submittedAt commit { oid } } }
      reviewThreads(last: 50) {
        nodes {
          isResolved path line
          comments(first: 50) { nodes { databaseId body createdAt author { login __typename } } }
        }
      }
      comments(last: 30) { nodes { databaseId body createdAt author { login __typename } } }
    }
  }
}'

fetch | jq --arg repo "$REPO" '
  .data.repository.pullRequest as $pr
  | def agent: (.body // "") | contains("<!-- vot");
    def human: (.author.__typename // "User") != "Bot";
    def trunc(n): if length > n then .[0:n] + "…" else . end;
  ([$pr.reviews.nodes[] | select((.body // "") | contains("<!-- vot:review"))] | sort_by(.submittedAt) | last) as $last
  | ($last.body // "" | capture("sha=(?<sha>[0-9a-f]{7,40})").sha // null) as $lastSha
  | [$pr.reviewThreads.nodes[] | select(.comments.nodes[0] | agent)] as $agentThreads
  # Thread replies to answer: non-agent human comments after the last agent comment in an agent thread.
  | [ $agentThreads[]
      | . as $t
      | ([$t.comments.nodes | to_entries[] | select(.value | agent) | .key] | max) as $lastAgentIdx
      | $t.comments.nodes[($lastAgentIdx + 1):][]
      | select((agent | not) and human)
      | {kind: "thread", comment_id: .databaseId, reply_to: $t.comments.nodes[0].databaseId,
         path: $t.path, line: $t.line, author: .author.login, createdAt, body: (.body | trunc(4000))} ] as $threadAnswers
  # Conversation comments to answer: human, non-agent, after the latest agent activity.
  | ([$last.submittedAt // empty] + [$pr.comments.nodes[] | select(agent) | .createdAt] | max) as $lastAgentConv
  | [ if $last then $pr.comments.nodes[]
        | select((agent | not) and human and .createdAt > $lastAgentConv)
        | {kind: "conversation", comment_id: .databaseId, reply_to: null, path: null, line: null,
           author: .author.login, createdAt, body: (.body | trunc(4000))}
      else empty end ] as $convAnswers
  | ($threadAnswers + $convAnswers) as $toAnswer
  | ($pr.author.login // "" | test("^renovate(\\[bot\\])?$"; "i")) as $isRenovate
  | {
      repo: $repo, number: $pr.number, url: $pr.url, title: $pr.title,
      body: ($pr.body // "" | trunc(20000)), author: ($pr.author.login // "ghost"),
      isBot: (($pr.author.__typename // "") == "Bot" or ($pr.author.login // "" | test("bot|renovate|dependabot"; "i"))),
      isRenovate: $isRenovate, isDraft: $pr.isDraft, prState: $pr.state,
      head: $pr.headRefOid, base: $pr.baseRefName,
      lastReview: (if $last then {id: $last.databaseId, sha: $lastSha, at: $last.submittedAt} else null end),
      state: (if $isRenovate then "SKIP_RENOVATE"
              elif $last == null then "NEW"
              elif $lastSha != $pr.headRefOid then "NEW_COMMITS"
              elif ($toAnswer | length) > 0 then "REPLIED"
              else "UP_TO_DATE" end),
      toAnswer: $toAnswer,
      waitingOnYou: ([$agentThreads[] | select((.isResolved | not) and (.comments.nodes | last | agent))] | length),
      agentThreads: [$agentThreads[] | {path, line, isResolved,
                       comments: [.comments.nodes[] | {id: .databaseId, author: .author.login, agent: agent,
                                   body: (.body | gsub("<!-- vot[^>]*-->"; "") | trunc(1500))}]}]
    }'
