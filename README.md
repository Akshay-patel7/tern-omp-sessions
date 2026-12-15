# omp Sessions 🛰️

**Mission control for your [omp](https://omp.sh) agents, right in [Tern](https://docs.stencil.so/tern/).**

Six agents, six tabs, and one of them has been quietly waiting for a "y/n" for twenty minutes. omp Sessions is a sidebar that keeps every session in view: who's working, who's stuck waiting for you, who's done, and the ones you swore you'd come back to.

<p align="center">
  <img src="docs/hero.png" alt="The omp Sessions sidebar: sessions grouped into Needs you, Working, Idle, Later and Closed" width="454">
</p>

## What you get

- 🙋 **Needs you**: agents waiting on an answer float to the top, so nobody sits there blinking at a prompt.
- ⚙️ **Working · Idle**: each session's title, its last words and how long it has been at it. A ✓ means it finished, a ⚠ means it didn't.
- 🔖 **Later**: set a session aside and it stays put, open or closed, until you're ready for it.
- 🗃️ **Closed**: sessions from the last week whose tab you closed, or that you right-clicked and chose **Move to closed** between turns. Click one and it comes back in a new tab (`omp --resume`).
- 👉 **Click to jump**: click any row to go straight to its tab, in any Tern session.
- 🧲 **It follows you**: the sidebar sticks to the left edge of whatever tab you're in and remembers how wide you like it.

## Save it for later

Right-click a session and choose **Save for later**, or press **⌥⇧⌘L** in the session itself. It moves to **Later** and stays there, even after you close its tab, until you choose **Back to active**.

<p align="center">
  <img src="docs/menu.png" alt="Right-clicking a session shows Go to session, Save for later and Copy" width="454">
</p>

## Fold what you don't need

Every section folds from its heading. Tuck Idle and Closed away and keep your eyes on what's moving.

<p align="center">
  <img src="docs/folded.png" alt="The sidebar with Idle and Closed folded" width="454">
</p>

## Shortcuts

| Keys | What it does |
| --- | --- |
| ⌥⇧⌘O | Show or hide the sidebar |
| ⌥⇧⌘L | Save the session you're in for later, or bring it back |

**Move to closed** is available between turns once omp has saved the session. It focuses the pane and uses Tern's normal close command, including session locks and confirmation prompts. If your prompt contains a draft or the sidebar can't check it, the pane stays open. To close a New or unsaved session, use Tern's own close command after saving anything you need.

Moving a session to Closed removes its Later mark only after the pane closes. Closing the pane normally keeps the mark. If the original project folder is missing, the sidebar won't reopen the session in another folder.

## Install

```sh
tern plugin install github.com/Akshay-patel7/tern-omp-sessions
```

Then press **⌥⇧⌘O**. Update with the same command plus `--force`. Remove with `tern plugin remove omp-sessions`.

### Hacking on it

Clone the repository and link the folder. Tern reloads the plugin every time you save a file:

```sh
git clone https://github.com/Akshay-patel7/tern-omp-sessions.git && tern plugin link tern-omp-sessions
```

## How it works

It is a window-only Tern plugin for macOS, with no build step. Keep `tern` and `omp` on your shell's PATH. Run the regression tests with `bun tests/run.mjs` (Bun fetches the test-only Luau runtime).

- **Running sessions** come from Tern's `cx.agents:list()`, and their changes from the `agent_state` and `agent_finished` events.
- **Matching tabs to sessions**: `sessions.pl` uses macOS's Perl to match the paths from `tern inspect --json` with omp's session files in `~/.omp/agent/sessions/`. Two sessions can have the same title, even in the same folder.
- **History**: Closed shows up to 40 rows from the past week. The sidebar scans up to 300 recent sessions plus open sessions, Later marks and sessions explicitly moved to Closed in the last week.
- **Storage**: Later marks, move times and state timers are kept in the plugin's `kv.json`.

### Known limits

- Save for later and Move to closed require a named session file. Giving an empty session a name doesn't necessarily create that file.
- Folded sections open again when you hide the sidebar or restart Tern.

## License

MIT. The code that makes the sidebar follow you between tabs is adapted from [Overseer](https://github.com/mmnavarr/overseer) (MIT); see [LICENSE](LICENSE). The screenshots show made-up sessions.
