# calamus

TUI text editor and pager, as a program and as a library.

## Boundaries

- `texteditutil` holds all editing without a screen: buffers, selections,
  actions, options, row layout, key tables. A change to how text is edited goes
  there. calamus draws and dispatches.
- `docutil` parses documents and records which source lines a block came from.
- `tuiutil` is the program loop, input and styles.
- conchula depends on calamus. calamus never depends on conchula.
- Library code never reads `ENV`, `STDIN` or `Dir.current` and never calls
  `exit`: conchula runs many sessions in one process. Only `src/main.cr` and
  `src/calamus/cli.cr` may. Class variables hold only ids and
  caches, never the state of one session.

## Layout

| Path                               | Holds                                            |
|------------------------------------|--------------------------------------------------|
| `src/calamus.cr`                   | library entry, starts nothing                    |
| `src/main.cr`                      | program entry                                    |
| `src/calamus/cli.cr`               | options, configuration file, piped input         |
| `src/calamus/app.cr`               | `App`: buffers, view switch, questions, commands |
| `src/calamus/pager.cr`, `pager/`   | read-only view, its keys and `CommandTable`      |
| `src/calamus/render.cr`, `render/` | document renderer, styles, emoji                 |
| `src/calamus/widgets/`             | `Editor`, its keymap, prompt, viewport, help     |

## Rules

- The raw view is the `TextEditUtil::Buffer` itself. The rendered view is
  generated from it and never edited or listed as a buffer.
- Open files to edit through the backend, never `Pager.file`, which replaces
  invalid UTF-8 and would corrupt the file on save.
- `Markdown::Layout#line_at` and `#row_at` map rendered rows to source lines, one
  mapping per top-level block.
- Leaving the raw view ends insert mode.
- Add a `:` command in `App#add_commands` only; the prompt, help and
  configuration file read the same table. Pass `raw: true` when an argument is a
  path, so its spaces survive.
- `Pager::Model` hooks (`folds`, `extra_keys`, `footer_override`, `extra_help`)
  serve conchula's shell and session server.

## Checks

- `make spec`, `make check`.
- `packager build` writes the release archives to `dist/`. It runs `make release`,
  which compiles against the published shards, not the local checkouts.
- `spec/terminal_spec.cr` builds the program and drives it with `xpty`. The app
  draws on the alternate screen, and after escape a spec waits for `NORMAL`
  before the next key.
- `spec/app_spec.cr` drives `App` without a terminal; call `init` first, or the
  editor has no focus.
- Local checkouts of the sibling shards come in through `shard.override.yml`,
  which git ignores. Never commit path entries in `shard.lock`.
