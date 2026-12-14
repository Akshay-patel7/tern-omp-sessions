# omp Sessions

A [Tern](https://docs.stencil.so/tern/) sidebar that lists your [omp](https://omp.sh) sessions instead of your worktrees. Click a session to jump to it.

- **Needs you · Working · Idle**: every omp session running in the window, grouped by state, with its title, last message and how long it has been in that state.
- **Later**: sessions you set aside to come back to. They stay there, open or closed, until you bring them back.
- **Closed**: omp sessions from the last 7 days whose tab is closed. Click one to reopen it in a new tab (`omp --resume`).
- The sidebar follows you from tab to tab on the left edge and remembers its width. Every section folds from its heading.

## Shortcuts

| Keys | What it does |
| --- | --- |
| ⌥⇧⌘O | Show or hide the sidebar |
| ⌥⇧⌘L | Save the session in the focused pane for later, or bring it back |

Right-click a row for **Go to session**, **Reopen in a new tab**, **Save for later** and **Back to active**.

## Install

```sh
tern plugin install github.com/Akshay-patel7/tern-omp-sessions
```

Update with the same command plus `--force`. Remove with `tern plugin remove omp-sessions`.

To work on it, clone the repository and link the folder; Tern reloads the plugin whenever you save a file:

```sh
git clone https://github.com/Akshay-patel7/tern-omp-sessions.git && tern plugin link tern-omp-sessions
```

## How it works

It is a window-only Tern plugin (`window.luau`, `styles.css`):

- Running sessions come from Tern's `cx.agents:list()`, and their state changes from the `agent_state` and `agent_finished` events.
- Closed and Later sessions come from omp's session files in `~/.omp/agent/sessions/`. The first two lines of each file hold its title, id and folder. The plugin reads them again every minute and whenever an omp session starts or exits.
- An open tab is matched to its session file by title.
- Later marks and state timers are kept in the plugin's `kv.json` under Tern's plugin data folder.

**Limits**

- Two sessions with exactly the same title can't be told apart.
- A session can be saved for later only once omp has named it, which happens after its first reply.
- Folded sections open again when the sidebar is hidden or Tern restarts.

## License

MIT. The follow-the-tab and sizing logic is adapted from [Overseer](https://github.com/mmnavarr/overseer) (MIT); see [LICENSE](LICENSE).
