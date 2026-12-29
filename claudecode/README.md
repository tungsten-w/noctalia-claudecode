# AI Usage: Claude, Codex, OpenCode

Watch your Claude Code subscription burn down without leaving the bar: rate-limit
windows, token consumption, estimated cost, daily activity and a per-model breakdown,
refreshed in the background and mirrored into a bar pill, a click panel and a desktop
tile. Ported from the original [Dank Material Shell plugin](https://github.com/titeya/dms-claudecode)
by Nicolas Bellamy.

Since 2.0 the click panel has tabs: **All**, **Claude**, **Codex**, **OpenCode**,
**Antigravity** and **Local**.
All shows every account of every tool, the week stacked per tool and the grand total. A bar pill
shows a Claude account, `codex`, `opencode`, `antigravity` or `local` (its Profile setting); the desktop and
lock screen tile shows All.

It reads the usage Anthropic already reports for your own account, using the credentials
Claude Code holds, so it covers the real subscription rate windows — the 5-hour
session, the plan-wide week, and the model-scoped week a plan carries when it has one
— rather than counting local tokens and guessing. There is no companion CLI to install and
no second config file to keep in sync: enable the plugin and the numbers are there.

Past the quota percentage it carries what a percentage alone leaves out — token counts
for today, this week and this month, their estimated cost in USD or EUR at live model
prices, a Monday-to-Sunday activity chart, a per-model breakdown for the week, all-time
session and message totals, and a selector for switching between CCS profiles. The bar
pill, the panel and the desktop tile all read one shared fetch, so putting up all three
costs one process.

## Plugin

| Field | Value |
| --- | --- |
| ID | `tungsten/claudecode` |
| Entries | Bar widget: `pill`; panel: `popout`; desktop widget: `panel`; service: `service` |

The `service` entry is headless and owns the single fetch loop; `pill`, `popout` and
`panel` are thin clients that watch the state it publishes. Entry ids are unique across
entry types, which is why the click panel is `popout` while the desktop tile keeps the
older id `panel`.

## Requirements

- A Noctalia build at plugin API level 43 or newer.
- An authenticated Claude Code install, i.e. `~/.claude/.credentials.json` exists.
- `jq` and `curl` on `PATH`. The service checks for both and reports a status instead of
  running when either is missing.
- `python3` for the Codex, OpenCode and Antigravity tabs (standard library only). Without it, or
  without any of these tools, the Claude side works unchanged.
- `bash`, plus the usual base userland that `get-claude-usage` calls: `awk`, `grep`,
  `date`, `cut`, `tr`, `wc`, `cat`, `head`, `find`, `xargs`, `basename`, `mktemp`,
  `mkdir`, `mv`, `rm`, `seq` and `sort`. These ship with coreutils, findutils and gawk on
  every supported distribution.

## Usage

Add the **AI Usage: Claude, Codex, OpenCode** widget to a bar from the Add-widget picker. The pill shows
the chosen rate window as `NN%`, colored by pacing: neutral when you are on or under
pace, warning when over pace, error when over quota, with an `↑` cue when you are off
track. Hover it for a summary: the plan, then one row per rate window with how much is
gone, how long is left and the clock time it comes back, then today's and this week's
tokens with their cost.

- **Left-click** the pill opens the usage panel.
- **Right-click** forces a refresh.

`pill_extras` puts more beside the percentage: the time left in the window
(`17% · 3h 20m`), the pace against the clock (`↓16` is sixteen points under where the
window says you should be, `↑16` is sixteen over), both, or neither. It describes
whichever window the bar metric tracks — the 5-hour one under `both`, the same window
the ring follows, so the two never disagree. With pace showing, the bare `↑` off-track
cue steps aside; the number already says it.

Both are `[widget.actions]` defaults, so they are re-bindable in the bar's gesture
settings; the script's own `onClick` / `onRightClick` do the same thing if you remove a
binding.

The panel header names the plan the account is on in words — "Claude Team 5x", rebuilt
from the machine tokens the credentials file actually stores (`team`,
`default_claude_max_5x`). The same name heads the tooltip. Consumer Max plans use their
current names: a `max` account on the `_5x` tier reads "Claude Max" and on the `_20x`
tier "Claude Ultra", even though the credentials file still stores the old tokens.

The panel opens attached under the pill and carries the full detail: a card for every
rate window the plan reports, each with a reset countdown, the wall-clock time it lands
on, and a pacing bar, token consumption for today, this
week and this month with estimated cost, a Monday-to-Sunday activity chart you can hover
for a single day's tokens and cost, a per-model breakdown for the current week, all-time
session and message stats, and a profile selector that cycles the CCS instances found in
`~/.ccs/instances/*`. Refresh, settings and close buttons sit in its header.

Open or close it from a terminal with:

```sh
noctalia msg panel-toggle tungsten/claudecode:popout
```

Force a refresh without touching the bar:

```sh
noctalia msg plugin tungsten/claudecode:service all refresh
```

For an always-visible copy, add the desktop widget from the desktop-widget editor
(`noctalia msg desktop-widgets-edit`). It lays out the panel's All tab, on the
desktop or the lock screen; it takes no hover or click, so there are no tabs and the daily
chart has no per-bar detail.

## Settings

Plugin-wide settings live under Settings → Plugins; the rest are per-entry and appear
with the widget.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `refresh_interval` | `int` | `2` | Minutes between background fetches (2–15). |
| `left_profile` / `right_profile` | `string` | `default` / `pro2` | Profiles shown in the panel's two columns: `default` (`~/.claude`) or a `~/.ccs/instances/<name>` folder. |
| `left_label` / `right_label` | `string` | empty | Column titles; empty shows `Pro 1` / `Pro 2`. |
| `remote_hosts` | `string` | empty | Other machines to count, `name=user@host` separated by spaces. Pulled over SSH every `sync_interval` minutes. |
| `ssh_key` | `string` | empty | Private key for those machines; empty uses ssh's default keys. |
| `sync_interval` | `int` | `15` | Minutes between remote syncs (5–120). |
| `currency` | `select` | `auto` | Cost display: `auto` follows the locale, or force `usd` / `eur`. |
| `pill_metric` | `select` | `five_hour` | Which window the pill reports: `five_hour`, `seven_day`, or `both`. On an account with no 5-hour window (verified Ultra), `five_hour` and `both` show the weekly window instead. |
| `pill_style` | `select` | `glyph_text` | Pill appearance: glyph + percentage, a circular ring, or ring + percentage. |
| `pill_extras` | `select` | `none` | What rides beside the percentage: `countdown`, `pace`, `both` or `none`. |
| `show_glyph` | `bool` | `true` | Show the Claude glyph next to the percentage. |
| `ring_size` | `int` | `16` | Ring diameter in pixels (10–28). Keep it under the bar height or it clips. |
| `ring_thickness` | `int` | `3` | Ring stroke width in pixels (1–6). |
| `ring_color` | `color` | `#89B4FA` | Ring progress color, used only when a palette role does not resolve. |
| `ring_track_color` | `color` | `#585B70` | Ring background color, same fallback. |
| `accent` | `color` | `primary` | Desktop widget accent. |

Under `pill_metric = both` the ring tracks the 5-hour window only — the text still
carries both numbers. Two concentric rings do not read at bar size.

### Rate windows

The windows come from the API's own list rather than a fixed pair, so a plan gets
exactly the cards it is actually metered on: `Session (5h)`, `Weekly (7d)`, and on plans
that scope a week to one model, that model's own row — `Fable (7d)`. A window Anthropic
adds later appears on its own with no change here.

Each card colors by pace, whether quota is running ahead of the clock. Anthropic also
labels a window `high` or `critical` when it wants attention, and that outranks the pace
arithmetic, so a card never reads calm while the vendor is calling it urgent.

## How it differs from the DMS version

- Noctalia's `ui.*` has no arc primitive, so `ring.luau` generates an SVG and hands it to
  `barWidget.setImage`; the image loader rasterizes it through librsvg.
- An SVG needs literal hex, so `ring.luau` resolves each palette role with
  `noctalia.getColor` against the active theme, whatever its source.
- Inside the panel and the desktop widget, progress is still linear (`ui.progress`).
- The panel is a fixed 380×640 and scrolls; the DMS popout auto-sizes.

## Token counting

Token counts and costs come from the session transcripts in `~/.claude/projects`, over
files modified in the last 31 days. Claude Code writes one API response as several
transcript lines sharing a message id; each is counted once. Before 1.1.0 every line was
summed, so week and month totals and costs read about twice as high as they were.

## Architecture

- `get-claude-usage` — the data engine, a Bash script. The plugin runs it with `--json`;
  its default `KEY=value` output and the `tests/` suite are preserved unchanged.
- `claude-account` — the **Switch** button of the Claude tab (also `noctalia msg plugin
  tungsten/claudecode:service all switch`). It moves the login of the other column's profile
  into `~/.claude`, without a new `/login`, and puts the previous one away; each login exists
  once, since a copy would die at the first token renewal. Both profiles must be
  `~/.ccs/instances/<name>` with their own login.
- `get-tools-usage` — Codex, OpenCode and Antigravity, a Python script. With `--collect` it prints this
  machine's raw totals; `claude-usage-sync` runs that on each remote over SSH.
- `service.luau` — headless service: runs both scripts on the configured interval and
  publishes the parsed results as `usage`, `status` and `tools`.
- `shared.luau` — formatters, countdown math, pacing model and profile projection,
  required by the three UI entries so they cannot drift on how a number reads.
- `widget.luau` — the bar pill.
- `ring.luau` — the pill's circular-progress SVG.
- `panel.luau` — the click panel and the desktop tile.

## Notes

What this plugin touches, so nothing is a surprise:

- **Reads** `~/.claude/.credentials.json` for the OAuth token that authorizes the usage
  query, and enumerates `~/.ccs/instances/*` for the profile selector. The token is sent
  only to Anthropic.
- **Codex**: reads `~/.codex/auth.json` (and `~/.config/codex-accounts/homes/*/auth.json`)
  for the access token, sent only to `chatgpt.com/backend-api/wham/usage`, an undocumented
  endpoint, for the account's limits; never refreshes or rewrites it. Reads the session
  files for tokens. If the endpoint does not answer, the last limits recorded in the
  sessions are shown.
- **Local**: models that run on the machine itself (llama.cpp, Ollama…) and are used through
  OpenCode, under a provider named `local`, `ollama`, `lmstudio`, `llama.cpp`, `llamacpp` or
  `vllm`. They are taken out of the OpenCode numbers. Requests sent to the model server by
  another program are not counted.
- **OpenCode**: opens `~/.local/share/opencode/opencode*.db` read-only. The free models'
  limit comes from the last refused request (`provider.free-limit` and its wait): OpenCode
  reports no percentage before that. The panel and the pill turn red until the reset.
- **Antigravity**: opens the CLI's conversations (`~/.gemini/antigravity*/conversations/*.db`)
  read-only for the tokens, and runs `agy usage --json` at most every 5 minutes for the
  limits; the login itself is never read. The format is internal to Antigravity and can change
  with an update. Limits are those of one Google account; the cost is what the tokens would
  cost on the API. Conversations of the Antigravity IDE kept in another format are not counted.
- **Remote machines**: `get-tools-usage --collect` runs there through `python3 -`, asks for
  the Codex limits from there, keeps its session cache in `~/.cache/noctalia-claudecode/`,
  and returns totals only: no token, no conversation.
- **Network**: the Anthropic usage API for your account's rate windows; LiteLLM's public
  model-price table to cost the tokens; Frankfurter (ECB rates) for USD to EUR. All over
  HTTPS, on the refresh interval.
- **Spawns** `get-claude-usage` through `bash`.
- **Writes** small caches next to Claude Code's own files: `~/.claude/pricing-cache.json`
  (refreshed daily), `~/.claude/usage-cache*.json` (the last usage response), and
  `~/.claude/usage-cache*-refresh.json` (a remembered refresh failure). When the access
  token has expired it also rewrites `~/.claude/.credentials.json` with the refreshed
  token, the way Claude Code does.
- **Caches** the rows it extracts from `~/.claude/projects/**/*.jsonl` under
  `${XDG_CACHE_HOME:-~/.cache}/noctalia-claudecode/`, so a refresh re-reads only the
  session files that changed. Deleting that directory is safe; the next run rebuilds it.

Localized in English. Translations for other locales are welcome through
[Noctalia Translate](https://i18n.noctalia.dev).

## Development

Point a `path` source at the repository root (the folder holding `catalog.toml`);
Luau edits hot-reload on save, manifest changes need a config reload.

```sh
noctalia msg plugins source add claudecode-dev path ~/dev/noctalia-claudecode
noctalia msg plugins enable tungsten/claudecode
```

Run the account-switch tests with `bash tests/test-claude-account.sh`, the data-engine tests with `bash tests/test-get-claude-usage.sh` and
`python3 tests/test-get-tools-usage.py`. They mock `curl`,
so they need no network and no credentials.

## AI assistance

This plugin was built with AI assistance, and not in a small way: the port from Dank
Material Shell and everything since — the rate-window handling, the generated bar ring,
the two panels, the Bash data engine — were written with Claude Code. The author
directed the work and verified it by running it: every surface exercised on a live
shell, every setting toggled, the data engine's suite run. The author has not read all
~3,400 lines line by line, and would rather say so than imply an audit that did not
happen.

It is written to be read. Plain Luau and Bash, nothing minified, obfuscated or
machine-emitted; a comment on every non-obvious decision saying why it is that way
rather than what it does; and a 92-assertion suite over the data engine's parsing that
needs no network and no credentials to run. If a reviewer finds a line whose purpose is
not clear from the code and its comment, that is worth an issue.

## License

[MIT](LICENSE)

## Usage page of clawd-office

With `office_host` set (`user@host`), the service runs `office-export` after each refresh and
sends its JSON over SSH to `~/.config/clawd-office/usage.json` on that machine: limits, tokens and
cost per day, account and machine, models, hours. Totals only: no transcript, login or account id.
