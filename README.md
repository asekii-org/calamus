# calamus

A headless text editing backend for Crystal, ported from
[Kakoune](https://kakoune.org). Calamus holds the text, selections and
history of an editor and performs Kakoune's normal and insert mode operations
on them: a line-based buffer with an undo tree, diff-based reload and change
tracking, multiple selections, text object selectors, a regex engine that
runs forward and backward, registers, macros, completion, and an optional
tree-sitter layer for highlighting, folding, indentation and node motions.
Drawing, key bindings and the command line are left to the application.

The [guides](guides/index.rst) cover each part in depth.

## Installation

Add the shard to `shard.yml` and run `shards install`:

```yaml
dependencies:
  calamus:
    github: asekii-org/calamus
```

Calamus needs Crystal 1.22.0 or later. The syntax layer also needs a C
compiler and tree-sitter grammars (see [Syntax](#syntax)).

## Usage

```crystal
require "calamus"          # buffers, selections, actions, registers, regex
require "calamus/syntax"   # adds the tree-sitter layer
```

```crystal
editor = Calamus::Editor.new
buffer = editor.buffers.create("scratch", "hello world\nfoo bar\n")
view = editor.open_view(buffer)

view.run(
  Calamus::Actions::SelectWord.new(:next_start), # Kakoune w
  Calamus::Actions::ChangeCase.new(:upper),      # Kakoune ~
)
buffer.to_s              # => "HELLO world\nfoo bar\n"
view.selections.describe # => "1.1,1.6"

view.run(Calamus::Actions::Undo.new)
buffer.to_s              # => "hello world\nfoo bar\n"
```

### The model

- `Editor` owns the buffers (`#buffers`), the registers shared by all views
  (`#registers`) and recorded macros (`#macros`).
- `Buffer` is the text, as lines ending in `"\n"`, with its undo tree, change
  log, file binding and encoding.
- `View` shows a buffer: its selections, their history and a jump list. Every
  Kakoune command is an `Action` run on a view with `View#run`; one call is
  one undo step.

All three are scopes holding options and hooks; a view inherits from its
buffer, a buffer from the editor.

### Positions and ranges

- `Coord.new(line, column)` is 0-based, with the column in bytes.
- `LineCount`, `ByteCount`, `CharCount` and `ColumnCount` are distinct unit
  types; integers convert to them where an argument expects one.
- `Buffer` edits take exclusive `Range(Coord, Coord)`s.
- A `Selection` (anchor, cursor) includes both ends; the cursor may come
  before the anchor.

### Buffers

```crystal
buffer = Calamus::Buffer.new("one\ntwo\n")
buffer.insert(Calamus::Coord.new(1, 0), "1.5\n")
buffer.replace(Calamus::Coord.new(0, 0)...Calamus::Coord.new(0, 3), "ONE")
buffer.erase(Calamus::Coord.new(1, 0)...Calamus::Coord.new(2, 0))
buffer.commit_undo_group
buffer.undo

buffer.changes_since(timestamp)      # edits since a #timestamp
buffer.line_modifications(timestamp) # the same, by lines

file = Calamus::Buffer.read("notes.txt")
file.save                            # to its own file
file.save("copy.txt", force: true)
file.reload if file.changed_on_disk?
```

`Editor#buffers` (`BufferManager`) creates, opens, looks up, renames and
deletes buffers by unique name. Undo history is a tree: `#undo`, `#redo`,
`#move_to(history_id)`. `Diff.compute(a, b)` gives the line diff reloads
use.

### Selections

`View#selections` is a `SelectionList`: sorted, never empty, with one main
selection. Its edit methods work on every selection at once and can be used
without a view:

```crystal
buffer = Calamus::Buffer.new("foo bar\n")
list = Calamus::SelectionList.parse(buffer, "1.1,1.3 1.5,1.7")
list.replace("x")
buffer.to_s     # => "x x\n"
list.describe   # => "1.1,1.1 1.3,1.3"
```

`Selectors` holds the motions and text objects behind the actions, each a
function of a buffer and a selection.

### Actions

`Calamus::Actions` holds one struct per Kakoune command; each doc comment
names its key. Enum arguments accept symbols.

| Group | Actions |
|---|---|
| Moving and selecting | `MoveCursor`, `Goto`, `GotoLine`, `SelectWord`, `SelectToChar`, `SelectToLineEnd`, `SelectToLineBegin`, `SelectWholeLines`, `TrimPartialLines`, `SelectMatching`, `SelectAll`, `SelectObject`, `SelectSurrounding`, `RepeatLastSelect` |
| Shaping selections | `SplitLines`, `SelectBoundaries`, `Trim`, `CopyToNextLines`, `Duplicate`, `Collapse`, `Flip`, `EnsureForward`, `MergeConsecutive`, `MergeOverlapping`, `KeepSelection`, `RemoveSelection`, `RotateSelections` |
| Editing | `Delete`, `Change`, `Yank`, `Paste`, `ReplaceChars`, `ChangeCase`, `Indent`, `Deindent`, `JoinLines`, `Align`, `CopyIndent`, `TabsToSpaces`, `SpacesToTabs`, `AddEmptyLines`, `RotateContents`, `ToggleComment` |
| Insert mode | `EnterInsert`, `Type`, `EraseBefore`, `EraseAfter`, `MoveInsertCursor`, `InsertRegister`, `ExitInsert`, `RepeatLastInsert`, `CommitUndoGroup`, `UpdateCompletion`, `ExplicitComplete`, `SelectCandidate`, `ToggleAutoComplete` |
| Search | `Search`, `SearchNext`, `SelectMatches`, `SplitMatches`, `KeepMatching`, `UseSelectionAsPattern` |
| History, registers, buffers | `Undo`, `MoveInHistory`, `UndoSelections`, `SaveSelections`, `RestoreSelections`, `PushJump`, `JumpBackward`, `JumpForward`, `ToggleMacroRecording`, `ReplayMacro`, `SwitchBuffer`, `GotoLastBuffer`, `GotoFile` |
| Syntax (`calamus/syntax`) | `SelectNode`, `ExpandNode`, `ShrinkNode`, `SelectChildren`, `SelectSibling`, `SelectMatchingNode`, `SelectTextObject`, `GotoTextObject`, `SelectReferences`, `GotoDefinition`, `Rename`, `DeleteNode`, `RaiseNode`, `SwapNode`, `IndentByTree` |

New actions subclass `Action`:

```crystal
record Shout < Calamus::Action do
  def call(view : Calamus::View) : Nil
    view.selections.upcase
  end
end

view.run(Shout.new)
```

### Insert mode and completion

```crystal
view.run(
  Calamus::Actions::EnterInsert.new(:append),
  Calamus::Actions::Type.new(" fo"),
  Calamus::Actions::UpdateCompletion.new,
)
view.completion.try &.candidates # => [Candidate("foobar"), …]
view.run(Calamus::Actions::SelectCandidate.new, Calamus::Actions::ExitInsert.new)
```

`Options::COMPLETERS` lists the completers tried in order, the first with
candidates winning: `Completers::Words`, `Lines`, `Filenames`, and
`Locals` with the syntax layer. New completers subclass `Completer` and
return a `Completion` from `#complete(view)`.

### Search

```crystal
view.run(Calamus::Actions::SelectAll.new,
         Calamus::Actions::SelectMatches.new(Calamus::Pattern.new(%q(\d+))))
```

`Pattern.new(source)` compiles a regex in Kakoune's dialect (see
[Regex syntax](#regex-syntax)); `#match(string, offset, backward: true)`
searches backward. Actions without a pattern use the `/` register.

### Options and hooks

```crystal
editor[Calamus::Options::INDENTWIDTH] = 2
buffer[Calamus::Options::INDENTWIDTH] = 0   # tabs, in this buffer only

WRAP = Calamus::Option(Int32).new("wrap_width", 80)

editor.hooks.on(Calamus::BufferCreate, group: "setup") do |event|
  event.buffer[Calamus::Options::TABSTOP] = 4
end
editor.hooks.remove("setup")
```

| Option | Default |
|---|---|
| `ALIGNTAB` | `false` |
| `AUTOCOMPLETE` | `true` |
| `COMMENT_LINE` | `"#"` |
| `COMMENT_BLOCK_BEGIN`, `COMMENT_BLOCK_END` | `""` |
| `COMPLETERS` | `{Filenames, Words(all_buffers: true)}` |
| `DISABLED_HOOKS` | `nil` (a `Pattern` of hook groups) |
| `EXTRA_WORD_CHARS` | `{'_'}` |
| `IGNORED_FILES` | `^(\..*\|.*\.(o\|so\|a))$` |
| `INDENTWIDTH` | `4` (`0` indents with tabs) |
| `MATCHING_PAIRS` | `( ) { } [ ] < >` |
| `PATH` | `{"./", "%/", "/usr/include"}` |
| `STATIC_WORDS` | `[]` |
| `TABSTOP` | `8` |
| `FILETYPE` (syntax) | `nil` |
| `PARSE_TIMEOUT` (syntax) | `500.milliseconds` |

Events are plain structs: `BufferCreate`, `BufferOpenFile`,
`BufferNewFile`, `BufferClose`, `OptionChanged`, `ActionPre`, `ActionPost`,
`RegisterModified`, `InsertBegin`, `InsertEnd`, `InsertChar`,
`InsertDelete`, `InsertMove`, `InsertCompletionShow`,
`InsertCompletionHide`, and with the syntax layer `SyntaxUpdate` and
`LanguageChange`. Any value can be an event: `scope.hooks.run(MyEvent.new)`.

### Registers, macros and jumps

`View#register(name)` and `View#set_register(name, values)` read and write
registers. Register names follow Kakoune:

| Register | Holds |
|---|---|
| `a`–`z` | text, macros, saved selections |
| `"` | default yank and paste |
| `^` | default saved selections |
| `@` | default macro |
| `/` | search patterns, newest first |
| `\|`, `:`, `\` | free history registers |
| `_` | nothing |
| `%` | buffer name (read-only) |
| `.` | selection contents (read-only) |
| `#` | selection indices (read-only) |
| `0`–`9` | regex capture groups |

`ToggleMacroRecording` and `ReplayMacro` record and replay actions in
`Editor#macros`. `View#jumps` is the jump list `Goto`, `Search` and other
far moves push to.

### Syntax

```crystal
require "calamus/syntax"

buffer[Calamus::Options::FILETYPE] = "python"
if syntax = buffer.syntax
  syntax.highlights(0...10) # => [Highlight(range, "keyword.function"), …]
  syntax.folds
  syntax.indent(3)
  syntax.text_objects("function")
  syntax.diagnostics             # => [SyntaxDiagnostic(range, severity, message), …]
  syntax.symbols                 # => nested SyntaxSymbol outline
  syntax.selection_ranges(Calamus::Coord.new(1, 2))
  syntax.node(Calamus::Coord.new(1, 2))
end
```

`Buffer#syntax` returns `nil` without a grammar for the file type. Grammars
are `libtree-sitter-<name>.so` libraries in `~/.local/lib`,
`/usr/local/lib`, `/usr/local/lib64`, `/usr/lib` or `/usr/lib64`; queries
are read from nvim-treesitter or Helix runtime directories
(`SyntaxLanguage.directories`). `SyntaxLanguage.install("python", "json")`
downloads prebuilt grammars and queries from the treesitter release; the
shard's `lib/treesitter/tools/grammars.sh install python json` builds them
from source. `editor.buffers.open(path)` sets `FILETYPE` from the file name,
extension or `#!` line when the buffer sets none.

`editor.syntax_index` resolves names across the buffers and the files below
its `roots` (from `tags.scm` and `locals.scm`):

```crystal
index = editor.syntax_index
index.roots = [Dir.current]
index.definitions(buffer, coord) # => [SyntaxLocation(path, range)]
index.references(buffer, coord)
index.hover(buffer, coord)       # => [TreeSitter::Index::Hover(language, line, docs)]
index.symbols("pars")            # => [{name, kind, SyntaxLocation}]
index.callers(buffer, coord)     # => [SyntaxCall(name, definition, calls)]
index.rename(buffer, coord, "new_name") # => {path => [ranges]}
view.run(Calamus::Actions::GotoDefinition.new, Calamus::Actions::Rename.new("new_name"))
```

## Formats

### Selection descriptions

`SelectionList#describe` and `SelectionList.parse` use Kakoune's notation:
`anchor_line.anchor_column,cursor_line.cursor_column` per selection,
counted from 1, separated by spaces, main selection first. Columns count
bytes unless `column_type:` is `ColumnType::Codepoint` or
`ColumnType::DisplayColumn`.

```
1.1,1.4 2.1,2.3
```

### File contents

`Buffer.decode` and `Buffer.read`:

- remove a leading UTF-8 byte order mark and set `#bom` to
  `ByteOrderMark::Utf8`;
- set `#eol_format` to `EolFormat::Crlf` when every line ends with `"\r\n"`,
  storing lines with `"\n"`;
- set `#final_eol` to `FinalEol::Missing` when the data does not end with a
  newline.

`Buffer#save` and `#encode` write the text back with the same encoding.
`WriteMethod::Overwrite` (default) writes into the existing file;
`WriteMethod::Replace` writes a new file and renames it over the old one.

### Regex syntax

| Syntax | Matches |
|---|---|
| `.` | any character, newlines included |
| `\N` | any character except a newline |
| `[abc]` `[^a-z]` | a character class; `\d \w \s \h` work inside |
| `\d` `\D` | a digit, a non-digit |
| `\w` `\W` | a word character (letter, digit, `_`), or not |
| `\s` `\S` | whitespace, or not |
| `\h` `\H` | horizontal whitespace, or not |
| `\n \r \t \f \v` | control characters |
| `\cX` | the control character of letter *X* |
| `\xHH` | a character by 2 hex digits |
| `\uHHHHHH` | a character by 6 hex digits |
| `\Q...\E` | literal text |
| `^` `$` | the start, the end of a line |
| `\A` `\z` | the start, the end of the subject |
| `\b` `\B` | a word boundary, or not |
| `\K` | resets the start of the match |
| `(...)` `(?<name>...)` `(?:...)` | capture, named capture, non-capturing group |
| `a\|b` | either |
| `* + ? {n} {n,} {n,m}` | greedy quantifiers; add `?` for lazy |
| `(?=...)` `(?!...)` | lookahead, negative lookahead |
| `(?<=...)` `(?<!...)` | lookbehind, negative lookbehind |
| `(?i)` `(?I)` | case-insensitive, case-sensitive from here on |
| `(?s)` `(?S)` | `.` matches newlines (default), or not |

POSIX classes (`[[:digit:]]`) are not supported. Lookarounds hold only
literals, `.` and classes. Counts go up to 1000. Escaping a non-special
character raises `PatternError`.

## Errors

| Exception | Raised when |
|---|---|
| `ActionError` | an action cannot run (Kakoune's message, e.g. `nothing to paste`) |
| `NoSelectionsError` | an action would leave no selection; selections are unchanged |
| `ReadOnlyError` | editing or saving over a read-only buffer |
| `BufferError` | a buffer name is already in use |
| `RegisterError` | an unknown or read-only register |
| `PatternError` | a regex does not compile (an `ArgumentError`) |
| `HookError` | hook handlers raised; holds their errors |
| `StaleIteratorError` | a `BufferIterator` outlived an edit (with `-Dcalamus_checks`) |

## License

MIT
