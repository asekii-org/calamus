# calamus — agent notes

Crystal shard: a headless Kakoune-style text editing backend (buffers,
multiple selections, actions, registers, macros, regex, completion, optional
tree-sitter syntax). No UI, key bindings or command line. Human docs:
`README.md`, `guides/*.rst`; API docs: `crystal docs`.

## Install

```yaml
dependencies:
  calamus:
    github: asekii-org/calamus
```

`shards install`. Crystal >= 1.22.0. Depends on `unicode_width` and
`treesitter`.

## Require

```crystal
require "calamus"         # everything except tree-sitter
require "calamus/syntax"  # Buffer#syntax, Options::FILETYPE/PARSE_TIMEOUT,
                          # node actions, IndentByTree, Completers::Locals,
                          # diagnostics, symbols, Editor#syntax_index,
                          # GotoDefinition, Rename, SyntaxLanguage.install
```

The syntax layer links tree-sitter: the treesitter shard compiles its
vendored runtime on first link, so a C compiler (`cc`) must be installed.
Grammars: `lib/treesitter/tools/grammars.sh install <lang>...` builds
`libtree-sitter-<lang>.so` into `~/.local/lib` and copies queries to
`${XDG_DATA_HOME:-~/.local/share}/tree-sitter/queries/<lang>/`; it needs
`yq` (mikefarah v4), `git`, `cc`, `c++`, `nm`, `flock` and `tar`.
`grammars.sh list` shows installed revisions. Without a toolchain:
`Calamus::SyntaxLanguage.install("python", "json")` downloads prebuilt
packs (Linux x64/arm64; raises `TreeSitter::GrammarPacks::Error`).

Compile flag: `-Dcalamus_checks` makes `BufferIterator`s raise
`StaleIteratorError` when used after an edit.

## Minimal use

```crystal
editor = Calamus::Editor.new
buffer = editor.buffers.create("name", "text\n")
view = editor.open_view(buffer)
view.run(Calamus::Actions::SelectAll.new, Calamus::Actions::Delete.new)
buffer.to_s
view.selections.describe
```

Kakoune key → action: each struct in `Calamus::Actions` names its key in
its doc comment (`grep -rn "Kakoune" lib/calamus/src/calamus/actions`).
Enum arguments accept symbols (`Goto.new(:buffer_end)`).

## Conventions that trip agents

- `Coord.new(line, column)`: 0-based, column in **bytes**.
- `SelectionList#describe`/`.parse`: 1-based `l.c,l.c`, space separated,
  **main selection listed first**, byte columns by default.
- `Selection` includes both ends; `Buffer#insert/erase/replace` take
  **exclusive** `Range(Coord, Coord)`.
- `Actions::GotoLine.new(line)` is 0-based.
- Buffer lines keep their `"\n"`; `buffer[i]` returns line *i* with it.
  `Buffer#string(range)` takes one range. `Buffer#name` is `String?`.
- `Editor#open_view` takes only buffers from `editor.buffers.create`/`open`;
  a standalone `Buffer.new` raises `ArgumentError`
  (`buffer is not managed by this editor`).
- A view starts with one selection on the first character.
- `View#run(*actions)` is one undo step and fires `ActionPre`/`ActionPost`
  per action. When an action raises, the actions before it in the same
  call stay applied. Direct `Buffer` edits need `buffer.commit_undo_group`
  before `#undo` sees them; view selections follow direct edits.
- Completion does not appear by itself: run `Actions::UpdateCompletion`
  (or `ExplicitComplete`) in insert mode, then `SelectCandidate`.
  `View#completion` is `nil` otherwise.
- `View#last_insert` records a completion as erases plus `Type`.
- Registers: `View#register(c)` / `View#set_register(c, values)`;
  `Registers` has no `[]?`. Dynamic registers `%` `.` `#` are read-only.
- Option values are stored as given: do not mutate an array/set after
  assigning it. `COMPLETERS` accepts a tuple
  (`{Calamus::Completers::Words.new}`).
- Regex dialect is Kakoune's: `.` matches newlines (use `\N` or `(?S)` to
  exclude), `^`/`$` are line anchors, no POSIX `[[:class:]]`, `\u` takes
  **6** hex digits, unknown escapes raise, lookarounds take no quantifiers
  or alternations, counts <= 1000.
- Search actions with `pattern: nil` read register `/`; `Search` stores
  its pattern there.
- `NoSelectionsError` is **not** an `ActionError`; rescue both. Selections
  are left unchanged when it is raised.
- `Buffer#syntax` returns `nil` unless `Options::FILETYPE` is set and a
  grammar named that is installed. `editor.buffers.open(path)` sets
  `FILETYPE` from the path or `#!` line (with `require "calamus/syntax"`);
  `buffers.create` does not. It reparses edits on each call;
  `SyntaxNode`s are valid until the next reparse.
- A missing query file (`highlights.scm`, `textobjects.scm`, `locals.scm`,
  `indents.scm`, `folds.scm`) silently empties that feature:
  `SelectTextObject` then raises `NoSelectionsError` ("no selections
  remaining"), `references` returns `nil`, `indent` returns `nil`.
- `SyntaxLanguage.register(SyntaxLanguage.new("alias", grammar))` looks up
  queries under `alias/`, not the grammar's name.
- `Syntax#diagnostics` → `Array(SyntaxDiagnostic(range, severity, message))`
  (severity `TreeSitter::Diagnostic::Severity`), `Syntax#symbols` → nested
  `SyntaxSymbol(name, kind, range, name_range, children)`,
  `Syntax#selection_ranges(coord)` innermost first. `folds` falls back to
  multi-line named nodes without `folds.scm`. Query kinds now include
  `tags.scm` and `diagnostics.scm`.
- `editor.syntax_index` (`SyntaxIndex`): set `#roots = [dir]` to index files
  (default none). `#definitions/#references/#hover/#callers/#callees/
  #rename_range(buffer, coord)`, `#rename(buffer, coord, name)` →
  `Hash(path, Array(Range(Coord, Coord)))?`, `#symbols(query)`. Locations
  are `SyntaxLocation(path, range)`; path = buffer name for open buffers.
  Buffers need a name and a syntax tree to be indexed. Tags names match
  across files by text.
- `Actions::GotoDefinition` raises `ActionError` "no definition found" and
  switches `view.buffer`; `Actions::Rename.new(name)` raises "no symbol under
  the cursor" and edits other buffers (opening files) in their own undo
  steps.
- Parses longer than `Options::PARSE_TIMEOUT` (500 ms) keep the previous
  tree; `Syntax#current?` is then `false`.

## Configuration

`scope[Calamus::Options::X] = value` on an `Editor`, `Buffer` or `View`;
lower scopes inherit. `scope.unset(option)`, `scope.local?(option)`.

| Option | Type | Default |
|---|---|---|
| `ALIGNTAB` | `Bool` | `false` |
| `AUTOCOMPLETE` | `Bool` | `true` |
| `COMMENT_LINE` | `String` | `"#"` |
| `COMMENT_BLOCK_BEGIN`, `COMMENT_BLOCK_END` | `String` | `""` |
| `COMPLETERS` | `Indexable(Completer)` | `{Filenames.new, Words.new(all_buffers: true)}` |
| `DISABLED_HOOKS` | `Pattern?` | `nil` (matches hook group names) |
| `EXTRA_WORD_CHARS` | `Indexable(Char)` | `{'_'}` |
| `IGNORED_FILES` | `Pattern` | `^(\..*\|.*\.(o\|so\|a))$` |
| `INDENTWIDTH` | `Int32` | `4`; `0` = tabs |
| `MATCHING_PAIRS` | `Indexable(Char)` | `( ) { } [ ] < >` |
| `PATH` | `Indexable(String)` | `{"./", "%/", "/usr/include"}` |
| `STATIC_WORDS` | `Indexable(String)` | empty |
| `TABSTOP` | `Int32` | `8` |
| `FILETYPE` (syntax) | `String?` | `nil`; set by `buffers.open` from the path |
| `PARSE_TIMEOUT` (syntax) | `Time::Span` | `500.milliseconds` |

Setting an option fires `OptionChanged(scope, option)`.

Query directories: `Calamus::SyntaxLanguage.directories` (array of
`QueryDirectory(path, QueryConvention::Nvim | Helix)`), searched in order;
defaults are the tree-sitter and nvim-treesitter directories under
`$XDG_DATA_HOME` (or `~/.local/share`) and `/usr/share/nvim/runtime`, then
Helix runtimes under `$XDG_CONFIG_HOME` (or `~/.config`), `/usr/lib64`,
`/usr/lib` and `/usr/share`. Changes apply to languages loaded later;
`SyntaxLanguage.unregister(name)` forces a reload. Injection language names
resolve through `SyntaxLanguage.configurations=` (empty by default).

## Outputs

- `Buffer#to_s`: the text with `"\n"` line ends; `Buffer#encode`: bytes as
  they would be saved (BOM, CRLF, final newline restored).
- `SelectionList#describe`: `"1.1,1.4 2.1,2.3"` (main first).
- `SelectionList#contents`: the selected strings, in buffer order.
- `Buffer#changes_since(ts)`: `Array(Change)` (`type` Insert/Erase,
  `begin`, `end`); `#line_modifications(ts)`: `LineModification(old_line,
  new_line, num_removed, num_added)`.
- `Syntax#highlights(lines)`: sorted disjoint `Highlight(range, name)` with
  nvim-treesitter capture names (`keyword.function`, `variable.parameter`).

## Errors

| Exception | Typical messages |
|---|---|
| `ActionError` | `no definition found`, `nothing to paste`, `no search pattern`, `register 'x' is empty`, `not in insert mode`, `already in insert mode`, `no previous jump`, `no next jump`, `no last buffer`, `unable to find file 'x'`, `recursive macros call detected`, `macros can only use the '@' and alphabetic registers`, `selections can only be saved to the '^' and alphabetic registers`, `The 'comment_line' option is empty, could not comment the line`, `no syntax tree for this buffer`, `no symbol under the cursor` |
| `NoSelectionsError` | `nothing selected`, `no selections remaining`, `no matches found: '<pattern>'`, `All selections wrapped` |
| `ReadOnlyError` | `buffer is read-only`, `cannot overwrite the file of a read-only buffer` |
| `BufferError` | `buffer name is already in use: 'x'` |
| `RegisterError` | `no such register: 'x'`, `register 'x' is read-only`, `register 'x' is computed from the selections` |
| `PatternError` (`ArgumentError`) | `regex parse error: <reason> at '<source with <<<HERE>>>>'` |
| `HookError` | `hook handler raised: <msg>`; `#errors` holds every handler error, raised after all handlers ran |
| `ArgumentError` | `cannot save a buffer without a path`, `buffer is not managed by this editor`, `'x' does not follow <line>.<column>,<line>.<column> format`, `the two selection lists don't have the same number of elements (2 vs 1)` |
| `File::AlreadyExistsError` | `Buffer#save(path)` onto another existing file without `force: true` |
| `TreeSitter::QueryError` | a query file does not compile |

## Extension points

All public; no `:nodoc:` API is meant for other projects (the `:nodoc:`
items — regex engine, undo tree, UTF-8 helpers, `unsafe_fetch` — are
internals).

- **Actions**: subclass `Calamus::Action`, implement
  `def call(view : Calamus::View) : Nil`; override `def insert_mode? : Bool`
  to return `true` for actions valid in insert mode. Run nested actions
  with `view.run`. Raise `Calamus::ActionError` for user-facing failures.

  ```crystal
  record Shout < Calamus::Action do
    def call(view : Calamus::View) : Nil
      view.selections.upcase
    end
  end
  ```

- **Completers**: subclass `Calamus::Completer`, implement
  `def complete(view : Calamus::View) : Calamus::Completion?` returning
  `Completion.new(candidates, range)` with
  `Completion::Candidate.new(text, info = nil)` and the buffer range the
  candidate replaces; return `nil` for no candidates. Register via
  `scope[Calamus::Options::COMPLETERS] = [My.new, Calamus::Completers::Words.new] of Calamus::Completer`.
- **Options**: `MY = Calamus::Option(T).new("my_option", default)`; read and
  write like built-ins.
- **Events**: any struct or value; `scope.hooks.run(MyEvent.new(...))`
  runs editor, then buffer, then view handlers.
  `hooks.on(Type, group: "g", once: false, always: false) { |e| }`,
  `hooks.remove("g")`, `scope.without_hooks { }` (skips all but `always`).
- **Languages**: `Calamus::SyntaxLanguage.register(language, name)` for a
  grammar under another name; `SyntaxLanguage.directories.unshift(QueryDirectory.new(path))`
  for own queries; `SyntaxLanguage#query(QueryKind::X)` returns a
  `LanguageQuery` with `each_capture`/`each_match` for custom captures.
- **Selectors**: `Calamus::Selectors.*(buffer, selection, ...)` return
  `Selection?` and can be used inside custom actions with
  `view.selections` editing methods (`replace`, `insert`, `edit_each`,
  `reselect`).
