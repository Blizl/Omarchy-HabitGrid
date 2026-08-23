# HabitGrid

**A contribution graph for your life.**

The graph that got you to code every day — now for everything else.

![The HabitGrid panel: a year of habit history as a contribution graph](preview.png)

HabitGrid is an [Omarchy](https://omarchy.org/) shell plugin. Press
`Super+Shift+H`, press `Enter`, and today's square turns green. That is the
whole interaction.

- **One keystroke to log.** No app to open, no form, no sync spinner.
- **A year at a glance.** 53 weeks of every habit, GitHub-style, with hover
  values and streaks.
- **Your data is a markdown file** in your own vault. No account, no cloud, no
  database. Open it in Obsidian and it reads like notes, because it is notes.

---

## Backends: the same panel, other data

The panel does not know what a habit is. It asks a **backend** for counts per
day, and draws them. Point it at GitHub and the same chip row carries your
commit graph next to your water intake.

```json
{
  "sources": [
    { "backend": "obsidian-markdown", "file": "~/Obsidian/MyVault/Habits.md" },
    { "backend": "github-contributions", "username": "your-handle" }
  ]
}
```

![One panel, two sources: habit chips and a GitHub chip sharing a chip row](design/backends.png)

Two backends ship with the plugin: `obsidian-markdown` (the default, and the
one this is really for) and `github-contributions` (read-only). Up to four can
be active at once, and writing a third of your own is
[about sixty lines](#writing-your-own-backend).

---

## Install

```sh
omarchy plugin add https://github.com/Blizl/Omarchy-HabitGrid --enable && ~/.config/omarchy/plugins/vliang.habitgrid/bin/setup
```

`omarchy plugin add` fetches the plugin and `--enable` puts it on the bar.
`bin/setup` then does the two things a plugin is not allowed to do for itself:
write a first-run config and bind `Super+Shift+H`. Both halves are safe to
re-run — an existing config is kept, and the keybinding block is rewritten in
place rather than appended a second time.

| Flag | Effect |
|---|---|
| `bin/setup --skip-keybindings` | set up without touching your Hyprland config |
| `bin/setup --override-keybindings` | take `Super+Shift+H` even if something else owns it |

**What it touches.** No files outside
`~/.config/omarchy/plugins/vliang.habitgrid`, `~/.config/habitgrid`,
`~/.cache/habitgrid`, the habit file you point it at, and — only with your
consent — `~/.config/hypr/bindings.lua` are modified. Nothing runs in the
background and nothing phones home.

<details>
<summary>From a clone, if you would rather hack on it</summary>

```sh
git clone https://github.com/Blizl/Omarchy-HabitGrid ~/src/habitgrid
~/src/habitgrid/install.sh
omarchy plugin enable vliang.habitgrid center
```

`install.sh` copies the checkout into the plugins directory, deletes files an
older version left behind, and then runs `bin/setup` for you — same flags,
same result.
</details>

`./uninstall.sh` removes the plugin and the binding; `./uninstall.sh
--keybinding-only` removes just the binding. Neither touches your habit file.

**Requirements:** Omarchy 4.x (Quattro) and Python 3.11+. Nothing else — no pip
install, no node, no daemon.

### Try it before you track anything

The repo ships a year of sample history. Point the config at it and the panel
is full immediately:

```json
{
  "sources": [
    { "backend": "obsidian-markdown",
      "file": "~/.config/omarchy/plugins/vliang.habitgrid/demo/Habits-demo.md" }
  ]
}
```

Switch the path back to your own file when you have seen enough.

---

## Using it

| | |
|---|---|
| `Super+Shift+H` | open / close the panel |
| `h` `l` or `←` `→` | previous / next habit |
| `j` `k` or `↑` `↓` | move the cell cursor a day, showing that day's value |
| `w` `b` | move the cell cursor a week |
| `Enter` / `Space` / `+` | **+1 today** for the selected habit |
| `x` | −1 today, floored at zero — the undo for a mis-tapped `+1` |
| `1`–`9` | jump to the *n*th habit |
| `[` `]` | previous / next habit, cycling |
| `H` `L` | previous / next **year** |
| `0` | back to the rolling past year |
| `Esc` | close |

With the mouse: click a chip to switch habits, click **+1** or today's square to
log, hover any square for its exact value. Right-clicking today is the same
undo as `x`. Middle-clicking the bar icon re-reads the file without opening
anything, and the icon lights up once every habit has been logged today.

### Looking at a past year

![The same panel showing 2025](design/year-view.png)

The stepper in the header walks back through the years you have data for.
Every view is the same shape — 53 weeks — so nothing moves when you step; only
the anchor changes. A past year is read-only: the `+1` becomes a **Today**
button that takes you back, the header counts the year instead of the day, and
the stats drop the current streak because a closed year does not have one.

Years appear in the stepper once they are over and have something in them, so a
new user never sees the control at all.

---

## Track your habits in Obsidian

The default backend keeps everything in **one markdown file** in your vault.

### 1. Point it at your vault

`~/.config/habitgrid/config.json`:

```json
{
  "sources": [
    { "backend": "obsidian-markdown", "file": "~/Obsidian/MyVault/Habits.md" }
  ]
}
```

The default is `~/Obsidian/2026_Notes_Sync/Habits.md`. **If the file does not
exist, HabitGrid creates it** from the starter below, so you can skip this step
entirely and move the file later.

### 2. The file

```markdown
# Habits

## Definitions

- water | goal: 8
- exercise | goal: 1
- read

## Log

### 2026-08-21

- water: 6
- exercise: 1
```

That is the whole format.

- **`## Definitions`** is your habit list, in the order the chips appear.
  `| goal: N` is optional — a habit without one is still tracked, it just
  scales its colours against your own typical day instead of a target.
- **`## Log`** holds one `### YYYY-MM-DD` section per day, newest first, with
  one `- habit: count` line per habit. Days you skipped simply are not there.

Three promises about that file:

1. **It is a normal note.** Open it in Obsidian, put it in a folder, link to
   it, add frontmatter.
2. **Anything else you write in it is preserved untouched.** Prose, tags,
   headings, HTML comments — HabitGrid rewrites the one count line it is
   changing and leaves every other byte exactly as it found it.
3. **Edits in Obsidian show up in the panel** within the pull interval (30s by
   default), or instantly if you middle-click the bar icon.

### 3. Adding, renaming, removing habits

Edit the `## Definitions` list in Obsidian. Add a line, and the chip appears.
Delete a line, and the chip goes away — the history stays in the log, so
putting the habit back brings its graph back with it.

### 4. Syncing

HabitGrid reads and writes one markdown file, so **any** vault sync works:
Obsidian Sync, Syncthing, or a vault inside a Drive/iCloud folder. There is no
account or API in the plugin at all.

Writes are safe across devices: every `+1` **re-reads the file immediately
before writing** and changes only the line it owns, then swaps the new file
into place atomically. Two devices incrementing the same day cannot truncate
each other's work, and a reader never sees a half-written file.

### 5. When something looks wrong

| Symptom | Cause |
|---|---|
| Panel says "No habits defined yet" | The file has no `## Definitions` list, or the path points somewhere else. Run `bin/habitgrid config` to see the path in effect. |
| A habit you added is missing | Its line does not match `- name | goal: N`. A malformed line is preserved but ignored, exactly like your prose. |
| Counts look stale | The vault has not synced yet, or the pull interval has not elapsed. Middle-click the bar icon. |
| Nothing at all | `bin/habitgrid list` prints the same data as the panel and the same errors, straight to your terminal. |

Errors from the backend appear in the panel itself rather than being swallowed.

---

## Link your GitHub

The `github-contributions` backend renders your real contribution graph in the
same panel. It is read-only: no `+1` button, because nobody commits by clicking
a square.

```json
{
  "sources": [
    { "backend": "github-contributions", "username": "your-handle" }
  ]
}
```

That is the whole setup for a public profile — **no token, no OAuth, no
account linking**. It reads the same public contributions page anyone can see
at `github.com/your-handle`.

Add it *alongside* your habits rather than instead of them, and both live in
one chip row:

```json
{
  "sources": [
    { "backend": "obsidian-markdown", "file": "~/Obsidian/MyVault/Habits.md" },
    { "backend": "github-contributions", "username": "your-handle" }
  ]
}
```

### Private contributions (optional)

To count contributions to private repositories, add a
[personal access token](https://github.com/settings/tokens):

```json
{
  "sources": [
    { "backend": "github-contributions", "username": "your-handle", "token": "ghp_..." }
  ]
}
```

A **classic** token needs the `read:user` scope; a fine-grained token needs no
extra permissions beyond the default read access to your own profile. With a
token the backend uses GitHub's GraphQL API instead of the public page.

### Switching back

Delete the GitHub entry from `sources`, or move it after your habits so the
default selection lands on a habit again. Nothing else changes, and no data is
touched either way: the GitHub backend only ever reads.

### When something looks wrong

| Symptom | Cause |
|---|---|
| "no such GitHub user: x" | Check the handle. It is the name in your profile URL, not your display name. |
| "GitHub refused the request (HTTP 403)" | Rate limited, or a bad token. The public page allows plenty of requests for a 5-minute refresh; wait a few minutes. |
| Squares look right but are hours old | Expected. The backend caches and never asks GitHub more than once every 5 minutes, whatever the pull interval says. |
| Offline | The last successful calendar is served from cache, so the panel keeps working. It only errors if there is no cache at all. |

---

## Follows your theme

Run `omarchy theme set` and the panel follows: background, border, chips, the
`+1` button, focus rings, tooltip. The **contribution squares stay green**,
because green means *done* — a red or pink ramp reads as a warning, and the
accent is already doing work as the button and the selection.

▶ [**design/theme-switching.mp4**](design/theme-switching.mp4) — 20 seconds of
the same panel through Catppuccin, Nord, Catppuccin Latte and Rose Pine. Only
the light and dark variants of the green ramp swap, following the theme's own
lightness.

If you would rather the squares matched your accent, set `"palette": "theme"`:

```json
{ "palette": "theme" }
```

It builds a four-step ramp from your accent with an explicit lightness spine,
and moves the focus ring and the `+1` button to neutral so they stay legible
against it. `"github"` (the default) and `"theme"` are the only two values, on
purpose — see [`design/DESIGN.md`](design/DESIGN.md) §14.

---

## Configuration

`~/.config/habitgrid/config.json`. Every field is optional; delete the file and
everything falls back to the defaults below.

```json
{
  "sources": [
    { "backend": "obsidian-markdown", "file": "~/Obsidian/MyVault/Habits.md" },
    { "backend": "github-contributions", "username": "your-handle" }
  ],
  "palette": "github",
  "sync": { "pullIntervalSeconds": 30, "pushMode": "immediate" }
}
```

| Field | Default | Meaning |
|---|---|---|
| `sources` | one markdown source | An ordered list of active backends. Each entry is a `backend` plus that backend's options. Max 4. |
| `sources[].backend` | — | A bundled backend's name, or an absolute path (`~` allowed) to your own executable. |
| `palette` | `"github"` | `"github"` for the fixed contribution greens, `"theme"` to derive the ramp from your accent. |
| `sync.pullIntervalSeconds` | `30` | How often to re-read from the backends. |
| `sync.pushMode` | `"immediate"` | Only `immediate` is implemented: a `+1` is written the moment you press it. |

Chips appear with the loggable habits first, then the other sources in the
order you listed them, with a divider between groups.

<details>
<summary>The older single-backend config still works</summary>

```json
{
  "backend": "obsidian-markdown",
  "backends": {
    "obsidian-markdown": { "file": "~/Obsidian/MyVault/Habits.md" }
  }
}
```

This is read as a one-element `sources` list. Nothing needs changing unless you
want a second source.
</details>

Bundled backend options:

| Backend | Option | Default | Meaning |
|---|---|---|---|
| `obsidian-markdown` | `file` | `~/Obsidian/2026_Notes_Sync/Habits.md` | The habit file. Created if missing. |
| `github-contributions` | `username` | — | Required. The GitHub handle to read. |
| `github-contributions` | `token` | — | Optional PAT for private contributions. |
| `github-contributions` | `minRefreshSeconds` | `300` | Floor on how often GitHub is asked. |

A malformed config never stops the plugin: it falls back to defaults and says
why. `bin/habitgrid config` prints exactly what took effect.

---

## Command line

The panel runs `bin/habitgrid` and nothing else, so anything it can do, you can
do from a terminal or a script:

```sh
bin/habitgrid list                 # every habit: today, streak, best, total
bin/habitgrid list --year 2025     # the same, for one year
bin/habitgrid increment water      # +1 for today, prints the new count
bin/habitgrid decrement water      # -1, floored at zero
bin/habitgrid view --habit water   # the exact JSON the panel renders
bin/habitgrid config               # the effective configuration
bin/habitgrid backend              # which executable would run
```

`--date YYYY-MM-DD` pretends it is another day, `--config PATH` uses another
config file, and `--source N` picks which source a habit belongs to when two
of them use the same name.

---

## Writing your own backend

A backend is an executable implementing two verbs. Point `backend` at its
absolute path and it is in charge of everything the panel shows.

### `<backend> list`

Print one JSON object on stdout and exit 0:

```json
{
  "canIncrement": true,
  "years": [2026, 2025, 2024],
  "habits": [
    {
      "name": "water",
      "label": "water",
      "goal": 8,
      "today": 5,
      "history": { "2026-08-21": 5, "2026-08-20": 8, "2026-08-18": 3 }
    }
  ]
}
```

| Field | Type | Required | Notes |
|---|---|---|---|
| `habits[].name` | string | yes | Non-empty. Habits without one are skipped. |
| `habits[].label` | string | no | What the chip shows, when that differs from the name the tooltip reads out. Defaults to `name`. |
| `habits[].goal` | positive integer or `null` | no | `null`, `0` or absent means "no goal": the ramp then scales against the habit's own typical day. |
| `habits[].today` | non-negative integer | no | Today's count. Absent falls back to `history[today]`, then 0. |
| `habits[].history` | object | yes | `{"YYYY-MM-DD": count}` covering the display window. Only days with data need to appear. |
| `canIncrement` | boolean | no | `false` hides the `+1` button and makes the increment keys inert for this source's chips. Anything else, including absent, means writes are accepted. |
| `years` | array of integers | no | Years you hold data for beyond the window you just sent, for the year stepper. Without it the stepper only offers years the visible history happens to touch. |

### `<backend> list --year YYYY`

The same output, restricted to that calendar year. A backend that ignores the
flag still works — the panel windows whatever it gets — but honouring it keeps
the payload small.

`history` is what the graph, the hover values and the streaks are made of, so
report at least `HABITGRID_HISTORY_DAYS` days back from today. A backend that
returns less still works; the graph is just emptier.

Chips appear in the order you print them, and the first habit is selected when
the panel opens.

### `<backend> increment <name>`

Add 1 to that habit for today, print **the single updated habit object** — the
same shape as one element of `habits` — and exit 0:

```json
{ "name": "water", "goal": 8, "today": 6, "history": { "2026-08-21": 6 } }
```

### `<backend> decrement <name>` (optional)

The same, one lower, floored at zero. Backends that do not implement it exit
non-zero and the panel reports that; nothing else breaks.

### Errors

Exit non-zero with one human-readable line on stderr. The panel shows that
line instead of the graph; it does not crash or blank. Unparseable stdout is
reported the same way.

### What the backend is told

Configuration arrives in the environment, so a backend in any language can read
it without an argument parser:

| Variable | Example | Meaning |
|---|---|---|
| `HABITGRID_BACKEND` | `obsidian-markdown` | The configured backend string. |
| `HABITGRID_TODAY` | `2026-08-21` | The date the plugin considers today. Honour it. |
| `HABITGRID_HISTORY_DAYS` | `371` | How many days of history to report. |
| `HABITGRID_OPT_*` | `HABITGRID_OPT_FILE` | One per key under `backends.<backend>`. |

Option keys become variable names by upper-casing and splitting camelCase:
`file` → `HABITGRID_OPT_FILE`, `apiToken` → `HABITGRID_OPT_API_TOKEN`,
`base-url` → `HABITGRID_OPT_BASE_URL`. Strings and numbers arrive as text,
booleans as `true`/`false`, arrays and objects as compact JSON.

The backend inherits the shell's environment, must not need a terminal, and has
15 seconds to answer.

### A complete backend

[`tests/fixtures/fake-backend`](tests/fixtures/fake-backend) is a conforming
backend in bash that has never heard of markdown — the test suite uses it to
prove the panel works against any implementation. Copy it as a starting point.

---

## How the colours are decided

The colour of a square is the only thing the graph encodes, so it is worth
knowing the rule:

```
level 0        count is zero
level 1..4     clamp(ceil(4 × count / reference), 1, 4)

reference =    the habit's goal, when it has one
               otherwise the 75th percentile of its active days
```

So with a goal, **level 4 means you met it**. Without one, a typical day for
that habit is level 4 — which is why a GitHub calendar with one 300-commit
afternoon still shows an ordinary week as green rather than as a faint smear.

**Streaks** count consecutive days with any activity, ending today, or ending
yesterday when today is still empty — an unlogged morning is not a broken
streak.

---

## Layout

| Path | What |
|---|---|
| `BarWidget.qml` | The bar slot: an icon, a tooltip, and the open/close contract the bar routes through. |
| `Panel.qml` | The panel: chips, header, +1, stats, tooltip, keyboard. |
| `ContributionGraph.qml` | The graph. Draws a finished model — no dates, no goals, no habit-file knowledge. |
| `DesignTokens.qml` | Every colour and measurement, themed or fixed, in one place. |
| `bin/habitgrid` | Front-end: config, backend resolution, streaks and levels. All the QML ever runs. |
| `bin/setup` | Post-install: a first-run config and the keybinding. What `omarchy plugin add` cannot do for us. |
| `bin/habitgrid-obsidian-markdown` | Default backend: one markdown file in a vault. |
| `bin/habitgrid-github-contributions` | Read-only backend: a GitHub contribution calendar. |
| `lib/` | The logic behind those: config, display maths, markdown, GitHub, keybindings. |
| `design/DESIGN.md` | The implementation spec this UI is built from. |
| `demo/Habits-demo.md` | A year of sample history. |

The QML is deliberately thin: it renders JSON and shells out. Every rule worth
testing lives in Python, where it can be tested without a compositor.

## Tests

```sh
./tests/run              # everything
./tests/run markdown     # only suites whose name matches
```

No display, no network, no real habit file: the shell suites run against a
throwaway `$HOME` under `/tmp`, the GitHub suite parses a fixture, and the QML
is type-checked against the real shell modules when Qt's `qmllint` is present.

## License

MIT. See [LICENSE](LICENSE).
