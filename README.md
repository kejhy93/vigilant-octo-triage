# PR agent

A small local agent that looks at every open pull request in the GitHub repos you own, has Claude write a triage summary once a day, and shows the state on your [Omarchy](https://omarchy.org) bar.

![widget: open PRs needing attention, usage vs budget](docs/popup.png)

## What it does

1. **Fetch:** one paginated GitHub GraphQL query (via `gh`) gets every open PR in your non-archived repos, with CI status, mergeability, review decision, size and age.
2. **Precompute:** `jq` works out totals and days since each PR's last update, so the model never has to count.
3. **Summarize:** `claude -p` (Haiku by default, no tools) writes a markdown report: TL;DR, needs your action, stale PRs, bot and dependency updates, changes since the last report, and a per-repo table.
4. **Deliver:** the report goes to `reports/` (`latest.md` is the newest), you get a desktop notification, and `status.json` is updated for the bar widget.

If no PR has changed since the last run, the Claude call is skipped, so a run costs nothing.

5. **Review:** PRs opened by humans are code-reviewed with a configurable Claude skill and the findings are posted as GitHub review comments (see [Code reviews](#code-reviews)).

## Requirements

- [`gh`](https://cli.github.com) logged in (`gh auth login`)
- [Claude Code](https://claude.com/claude-code) (`claude`) logged in
- `jq`, systemd (user session), `notify-send`
- Optional: Omarchy for the bar widget

## Install

```bash
git clone <this repo> ~/pr-agent
cd ~/pr-agent
./install.sh
```

`install.sh` creates `config` from `config.example`, installs and enables a systemd user timer (daily at 09:00, catching up after sleep), copies the Omarchy plugin into `~/.config/omarchy/plugins/`, puts the widget on the bar and does a first run.

## Code reviews

`review.sh` reviews a PR with a Claude skill (default [`mattpocock-skills:code-review`](https://github.com/mattpocock/skills), configurable) and posts the result as **one GitHub review**: inline comments on changed lines, plus a summary. It runs read-only in a temporary worktree of the PR; Claude has no write or network tools and posts nothing itself. The script validates the findings and posts them.

```bash
~/pr-agent/review.sh kejhy93/some-repo#12            # or a PR URL
~/pr-agent/review.sh owner/repo#12 --depth thorough  # quick | standard | thorough
~/pr-agent/review.sh owner/repo#12 --skill code-review --dry-run
```

**Rules**

- **No repeat reviews.** Each review carries a hidden marker with the reviewed commit. A PR with no activity since its last review is skipped (`--force` overrides).
- **New commits** → an **incremental** review of only the commits since the last reviewed one.
- **Replies only** → the agent **answers the comments you replied to** and doesn't re-review the code. It never resolves threads.
- **Renovate PRs are never reviewed.**
- **Daily run:** reviews up to `AUTO_REVIEW_MAX_PER_RUN` PRs opened by humans that were updated within `AUTO_REVIEW_MAX_AGE_DAYS` (no bots, no drafts). The report gets a *Code reviews* section: what was posted, threads awaiting your reply, and a copy-paste command for every other PR that can be reviewed.

The state comes from GitHub (via the hidden `<!-- vot -->` markers), so nothing is lost if the local folder goes away. Reviews post under your own account, as COMMENT reviews.

## Configuration

Edit `config`:

| Setting | Default | Meaning |
|---|---|---|
| `GITHUB_USER` | *(gh login)* | User whose owned repos are scanned |
| `MODEL` | `haiku` | Claude model alias for the summary |
| `MONTHLY_BUDGET_USD` | `1` | Monthly budget for usage tracking |
| `WARN_AT_PERCENT` | `80` | Critical notification threshold (both budgets) |
| `REVIEW_SKILL` | `mattpocock-skills:code-review` | Skill used for code reviews |
| `REVIEW_SKILL_ARGS` | `{fixed_point}` | Skill arguments; placeholders `{fixed_point}` `{depth}` `{pr_url}` `{pr_number}` `{repo}` |
| `REVIEW_DEPTH` | `standard` | `quick` (≤5 hard findings) · `standard` (≤10) · `thorough` (≤25, incl. smells and nits) |
| `REVIEW_MODEL` | `sonnet` | Model for reviews |
| `REVIEW_MAX_USD` | `2` | Hard cost cap per review |
| `REVIEW_MONTHLY_BUDGET_USD` | `15` | Separate monthly budget for reviews; auto-reviews stop when it's reached |
| `AUTO_REVIEW` | `true` | Review PRs opened by humans in the daily run |
| `AUTO_REVIEW_MAX_PER_RUN` | `3` | Max reviews per daily run |
| `AUTO_REVIEW_MAX_AGE_DAYS` | `14` | Only auto-review PRs updated within this many days |
| `AUTO_REVIEW_SKIP_DRAFTS` | `true` | Skip draft PRs |
| `FOLLOWUP` | `true` | Answer replies to the agent's review comments |

After `git pull`, re-run `./install.sh` to update the units and the widget. To change the schedule, edit `OnCalendar=` in `systemd/pr-agent.timer` and re-run `./install.sh`.

## Usage

```bash
./run.sh            # run now (skips Claude if nothing changed)
./run.sh --force    # always summarize
./run.sh --no-reviews  # summary only
./usage.sh             # PR checks and PR reviews, as separate tables with separate budgets
./usage.sh --reviews --runs 20
tests/run.sh           # offline tests
cat reports/latest.md
journalctl --user -u pr-agent
```

PR checks log to `usage.jsonl` and PR reviews log to `review-usage.jsonl`. Each has its own monthly budget, and spending on one never blocks the other. Costs are what the tokens would cost at API list prices, as reported by `claude --output-format json`. On a Claude subscription that is a measure of how much you use, not a charge.

## Bar widget

`omarchy-plugin/` is an Omarchy shell plugin (`vigilant-octo-triage.widget`). It shows the number of PRs that need attention (failing CI, merge conflicts, changes requested) and turns red on failing CI, a failed run, or usage over the warning threshold. Click it for details: PRs needing attention, review threads awaiting your reply, and Claude usage with separate Checks and Reviews rows (each PR row opens on GitHub). Middle-click runs the agent now.

The widget only reads `~/pr-agent/status.json` (override with `PR_AGENT_DIR` in the shell's environment). It never calls GitHub or Claude itself, and it renders all text as plain text.

## Files

```
run.sh          fetch → auto reviews → summarize → report, notify, log usage
fetch-prs.sh    GitHub GraphQL query
review.sh       code review / follow-up for one PR, or --auto
review-state.sh review state of a PR from GitHub (markers)
review_tools.py prompt rendering, finding validation, review payloads
prompts/        review and follow-up prompts
schemas/        structured-output schemas
tests/          offline tests
status.sh       builds status.json for the widget
usage.sh        usage summary
lib.sh          config loading
install.sh      setup
systemd/        user service and timer
omarchy-plugin/ bar widget
```
