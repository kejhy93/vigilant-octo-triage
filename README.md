# PR agent

A small local agent that looks at every open pull request in the GitHub repos you own, has Claude write a triage summary once a day, and shows the state on your [Omarchy](https://omarchy.org) bar.

![widget: open PRs needing attention, usage vs budget](docs/popup.png)

## What it does

1. **Fetch:** one paginated GitHub GraphQL query (via `gh`) gets every open PR in your non-archived repos, with CI status, mergeability, review decision, size and age.
2. **Precompute:** `jq` works out totals and days since each PR's last update, so the model never has to count.
3. **Summarize:** `claude -p` (Haiku by default, no tools) writes a markdown report: TL;DR, needs your action, stale PRs, bot and dependency updates, changes since the last report, and a per-repo table.
4. **Deliver:** the report goes to `reports/` (`latest.md` is the newest), you get a desktop notification, and `status.json` is updated for the bar widget.

If no PR has changed since the last run, the Claude call is skipped, so a run costs nothing.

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

## Configuration

Edit `config`:

| Setting | Default | Meaning |
|---|---|---|
| `GITHUB_USER` | *(gh login)* | User whose owned repos are scanned |
| `MODEL` | `haiku` | Claude model alias for the summary |
| `MONTHLY_BUDGET_USD` | `1` | Monthly budget for usage tracking |
| `WARN_AT_PERCENT` | `80` | Critical notification threshold |

After `git pull`, re-run `./install.sh` to update the units and the widget. To change the schedule, edit `OnCalendar=` in `systemd/pr-agent.timer` and re-run `./install.sh`.

## Usage

```bash
./run.sh            # run now (skips Claude if nothing changed)
./run.sh --force    # always summarize
./usage.sh          # cost and tokens: today / 7d / 30d / month / all time + projection
./usage.sh --runs 20
cat reports/latest.md
journalctl --user -u pr-agent
```

Costs are what the tokens would cost at API list prices, as reported by `claude --output-format json`. On a Claude subscription that is a measure of how much you use, not a charge.

## Bar widget

`omarchy-plugin/` is an Omarchy shell plugin (`vigilant-octo-triage.widget`). It shows the number of PRs that need attention (failing CI, merge conflicts, changes requested) and turns red on failing CI, a failed run, or usage over the warning threshold. Click it for details (each PR row opens on GitHub), middle-click to run the agent now.

The widget only reads `~/pr-agent/status.json` (override with `PR_AGENT_DIR` in the shell's environment). It never calls GitHub or Claude itself, and it renders all text as plain text.

## Files

```
run.sh          fetch → summarize → report, notify, log usage
fetch-prs.sh    GitHub GraphQL query
status.sh       builds status.json for the widget
usage.sh        usage summary
lib.sh          config loading
install.sh      setup
systemd/        user service and timer
omarchy-plugin/ bar widget
```
