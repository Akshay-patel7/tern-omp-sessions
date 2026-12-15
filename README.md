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

Right-click any row for **Go to session**, **Reopen in a new tab**, **Save for later**, **Back to active** and **Move to closed**. Move to closed ends the session's tab, so it's only offered when the session isn't working or waiting for an answer.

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

It is a window-only Tern plugin: `window.luau` and `styles.css`, with no build step.

- **Running sessions** come from Tern's `cx.agents:list()`, and their changes from the `agent_state` and `agent_finished` events.
- **Closed and Later sessions** come from omp's own session files in `~/.omp/agent/sessions/`, where the first two lines hold each session's title, id and folder. They are read again every minute and whenever an omp session starts or exits.
- **Matching tabs to sessions**: a tab is matched to its session file by title.
- **Storage**: Later marks and state timers are kept in the plugin's `kv.json`.

### Known limits

- Two sessions with exactly the same title can't be told apart.
- omp names a session after its first reply, and a session can't be saved for later until then.
- Folded sections open again when you hide the sidebar or restart Tern.

## License

MIT. The code that makes the sidebar follow you between tabs is adapted from [Overseer](https://github.com/mmnavarr/overseer) (MIT); see [LICENSE](LICENSE). The screenshots show made-up sessions.
