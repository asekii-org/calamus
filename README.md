# calamus

A text editor and pager for the terminal. It edits in the Kakoune style, where
you select first and act second, and shows documents either rendered or as raw
text you can edit.

[texteditutil](https://github.com/asekii-org/texteditutil) does the editing
underneath: buffers, selections, undo, search and highlighting.
[conchula](https://github.com/asekii-org/conchula) builds its `edit`, `pager`
and `format` commands on calamus.

## Installation

On 64-bit x86 Linux, install the latest release to `~/.local`; the same command
upgrades it:

```sh
curl -fsSL https://github.com/asekii-org/calamus/releases/latest/download/install.sh | sh
```

The program needs glibc 2.34 or newer and the shared libraries of OpenSSL 4,
libyaml, PCRE2, Boehm GC and zlib. The installer stops when one is missing.

To build from source, with Crystal 1.23:

```sh
shards install
make install            # to ~/.local/bin; PREFIX=/usr/local changes that
```

## Usage

```sh
calamus notes.md        # edit
calamus notes.md:12:5   # edit at line 12, column 5
calamus -p README.md    # read, rendered
man ls | calamus        # read piped text
```

| Option                | Does                                       |
|-----------------------|--------------------------------------------|
| `-p`, `--pager`       | show documents rendered, and quit with `q` |
| `-t`, `--theme NAME`  | use a theme, by name or from a YAML file   |
| `-c`, `--config FILE` | read this configuration file               |
| `-n`, `--no-config`   | read no configuration file                 |
| `-v`, `--version`     | print the version                          |
| `-h`, `--help`        | print the options                          |

Piped text opens as in the pager, without its colors.

Without a theme, or with `auto`, calamus uses `dark` or `light` to match the terminal's background, and follows when that
changes. Terminals that do not tell their colors get `dark`.

The themes are `ascii` (also `notty`), `charm-panther`, `charm-snow-leopard`, `dark`, `dracula`, `light`, `pink` and
`tokyo-night`. A theme file has the form of those in [`share/styles`](share/styles); JSON works too. Quote hex colors,
since `#` starts a comment in YAML:

```yaml
heading:
  color: "#00A4FF"
  bold: true
```

### Rendered and raw

`alt+r` switches a document between its rendered and raw view and keeps your
place. The raw view is the file itself, with its undo history; the rendered view
follows your edits, saved or not. `i` in the rendered view starts inserting at
the matching raw text. Within a long list or table the place can be a few lines
off.

Markdown, reStructuredText, AsciiDoc and man pages can be rendered. Files ending
in `.gz` are unpacked for reading only.

The rendered view has a scrollbar on its right border that can be dragged. The
window title names the open file.

### Keys

| Key             | Does                                 |
|-----------------|--------------------------------------|
| `ctrl+s`        | save                                 |
| `ctrl+q`        | quit                                 |
| `alt+r`         | switch between rendered and raw      |
| `:`             | run a command                        |
| `f1`            | show all keys                        |
| `i` `a` `o`     | insert before, after, on a new line  |
| `d` `c` `y` `p` | delete, change, copy, paste          |
| `Y` `ctrl+v`    | copy to and paste from the clipboard |
| `u` `U`         | undo, redo                           |
| `Q` `q`         | record and replay a macro            |
| `alt+z`         | close or open the fold at the cursor |
| `-` `+`         | close, open all folds                |

In files with a Tree-sitter grammar, the raw view marks lines that start a fold
beside their numbers. Click a marker to close or open its fold. A closed fold
opens when the cursor gets into it, as by a search.

### Drag and drop

In terminals with kitty's drag and drop protocol (kitty 0.47 or newer), drop
files on Calamus to open them. Text dropped on the raw view is inserted at the
pointer.

### Commands

| Command             | Does                                        |
|---------------------|---------------------------------------------|
| `:w [PATH]`         | save, or save as *PATH*                     |
| `:w! [PATH]`        | save, replacing what is there               |
| `:q`, `:q!`         | quit; with `!` without saving               |
| `:wq`, `:x`         | save and quit                               |
| `:e PATH`           | open a file                                 |
| `:b [NAME]`         | show a buffer, or list them                 |
| `:bn`, `:bp`        | show the next or previous buffer            |
| `:bd`, `:bd!`       | close the buffer; with `!` without saving   |
| `:view`             | switch between rendered and raw             |
| `:set OPTION VALUE` | set `theme`, `wrap`, `numbers` or `tabstop` |
| `:bind KEY COMMAND` | run a command on a key                      |
| `:NUMBER`           | go to a line                                |

### Configuration

`~/.config/calamus/config`, or `calamus/config` under `$XDG_CONFIG_HOME`, holds
one command per line, without the colon. Lines starting with `#` are comments.

```
# ~/.config/calamus/config
set theme dracula
set numbers off
set tabstop 4
bind ctrl+t toggle
```

`--theme` takes precedence over the file.

## Library

```yaml
dependencies:
  calamus:
    github: asekii-org/calamus
```

`require "calamus"` gives the parts and starts nothing. The library never
reads the working directory or standard input: pass it what it needs. Only `~` in
paths and the search for installed tree-sitter queries use the home directory and
the XDG variables.

The whole editor, in your program:

```crystal
require "calamus"

app = Calamus::App.new(Path[Dir.current])
app.open("notes.md", line: 12)
Calamus::TUI::Program.new(app, alt_screen: true, mouse: true, drops: true, colors: true).run
```

Only the editor widget, with a key of its own:

```crystal
require "calamus"

keymap = Calamus::Widgets::Editor::Keymap.modal
keymap.bind("ctrl+l", Calamus::Widgets::Editor::Command::Wrap)

editor = Calamus::Widgets::Editor.new("hello\n", keymap: keymap)
editor.width = 60
editor.height = 10
editor.focus
puts editor.view
```

`Calamus::Pager` is the read-only view and `Calamus::Markdown` the renderer.
`make docs` builds the API reference.

## Development

`make spec` runs the specs and `make check` checks the formatting. The terminal
specs build the program and drive it in a pseudo-terminal.

## License

MIT. The renderer and its styles derive from work by Charmbracelet; see
`LICENSE.charmbracelet`.
