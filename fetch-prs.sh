#!/usr/bin/env bash
# Usage: fetch-prs.sh <github-login>
# Prints JSON of all open PRs in non-archived repos owned by that user.
set -euo pipefail
USER_LOGIN="${1:?usage: fetch-prs.sh <github-login>}"
gh api graphql --paginate --slurp -F login="$USER_LOGIN" -f query='
query($login: String!, $endCursor: String) {
  user(login: $login) {
    repositories(first: 20, after: $endCursor, ownerAffiliations: OWNER, isArchived: false) {
      pageInfo { hasNextPage endCursor }
      nodes {
        nameWithOwner
        pullRequests(states: OPEN, first: 30, orderBy: {field: UPDATED_AT, direction: DESC}) {
          nodes {
            number title url isDraft createdAt updatedAt
            author { login }
            headRefName baseRefName additions deletions changedFiles
            mergeable reviewDecision
            labels(first: 10) { nodes { name } }
            reviewRequests(first: 10) { nodes { requestedReviewer { ... on User { login } } } }
            comments { totalCount }
            commits(last: 1) { nodes { commit { committedDate statusCheckRollup { state } } } }
          }
        }
      }
    }
  }
}' | jq '[.[].data.user.repositories.nodes[]
          | select(.pullRequests.nodes | length > 0)
          | {repo: .nameWithOwner, prs: [.pullRequests.nodes[] | {
              number, title, url, isDraft, createdAt, updatedAt,
              author: .author.login, branch: "\(.headRefName) -> \(.baseRefName)",
              size: "+\(.additions)/-\(.deletions) in \(.changedFiles) files",
              mergeable, reviewDecision,
              labels: [.labels.nodes[].name],
              reviewRequests: [.reviewRequests.nodes[].requestedReviewer.login // empty],
              comments: .comments.totalCount,
              lastCommit: .commits.nodes[0].commit.committedDate,
              ci: (.commits.nodes[0].commit.statusCheckRollup.state // "NONE")
          }]}]'
