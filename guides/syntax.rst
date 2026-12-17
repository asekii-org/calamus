======
Syntax
======

``require "calamus/syntax"`` adds tree-sitter parsing to buffers:
highlights, folds, indentation, text objects, local definitions and
references, and actions on syntax nodes. ``require "calamus"`` alone does
not link tree-sitter.

Setup
=====

The ``treesitter`` shard builds its vendored tree-sitter runtime on first
link, so a C compiler must be installed.

Grammars are shared libraries named ``libtree-sitter-<name>.so``, searched
in ``TreeSitter::Language.directories``: ``~/.local/lib``,
``/usr/local/lib``, ``/usr/local/lib64``, ``/usr/lib`` and ``/usr/lib64``.
``SyntaxLanguage.install`` downloads prebuilt grammars and their queries
from the treesitter release (Linux x64 and arm64) and returns their
``TreeSitter::GrammarPacks::Status``:

.. code-block:: crystal

   Calamus::SyntaxLanguage.install("python", "json")

The treesitter shard's script builds a grammar from source together with
its queries:

.. code-block:: sh

   lib/treesitter/tools/grammars.sh install python json
   lib/treesitter/tools/grammars.sh install path/to/tree-sitter-mylang

Queries are ``<language>/<kind>.scm`` files, searched in
``SyntaxLanguage.directories``, in order:

#. ``$XDG_DATA_HOME/tree-sitter/queries`` (where the script installs them)
#. ``$XDG_DATA_HOME/nvim/site/queries``
#. ``$XDG_DATA_HOME/nvim/lazy/nvim-treesitter/queries``
#. ``$XDG_DATA_HOME/nvim/lazy/nvim-treesitter-textobjects/queries``
#. ``/usr/share/nvim/runtime/queries``
#. Helix runtimes: ``$XDG_CONFIG_HOME/helix/runtime/queries``,
   ``/usr/lib64/helix/runtime/queries``, ``/usr/lib/helix/runtime/queries``,
   ``/usr/share/helix/runtime/queries``

``$XDG_DATA_HOME`` defaults to ``~/.local/share`` and ``$XDG_CONFIG_HOME``
to ``~/.config``. Each feature needs its query kind:

=============  ===========================================================
``QueryKind``  Used by
=============  ===========================================================
Highlights     ``Syntax#highlights``
Injections     embedded languages (``SyntaxLayer``)
Locals         ``#definition``, ``#references``, ``SelectReferences``,
               ``Completers::Locals``
Textobjects    ``#text_objects``, ``SelectTextObject``, ``GotoTextObject``
Indents        ``#indent``, ``IndentByTree``
Folds          ``#folds`` (multi-line named nodes without one)
Tags           ``#symbols``, ``SyntaxIndex``, ``GotoDefinition``, ``Rename``
Diagnostics    ``#diagnostics``
=============  ===========================================================

A missing query file leaves its feature empty; it does not raise.

Query conventions
-----------------

``QueryConvention::Nvim``
   nvim-treesitter layout: a file starting with ``; extends`` adds to the
   first file found without it, and a later highlight pattern wins.

``QueryConvention::Helix``
   Helix layout: the first file found is used, ``; inherits: a,b`` pulls in
   other languages' files, and an earlier highlight pattern wins.

Capture names of both conventions come out as nvim-treesitter names
(``keyword.function``, ``variable.parameter``, ``punctuation.bracket``,
…). Queries that fail to compile raise ``TreeSitter::QueryError``.

Add your own query directory in front to override or extend installed
queries:

.. code-block:: crystal

   Calamus::SyntaxLanguage.directories.unshift(
     Calamus::QueryDirectory.new("/path/to/queries"), # Nvim convention
   )
   Calamus::SyntaxLanguage.directories << Calamus::QueryDirectory.new("/path/to/helix", :helix)

Changes reach languages loaded afterwards; call
``SyntaxLanguage.unregister(name)`` to make the next lookup reload one.

Parsing a buffer
================

Set ``Options::FILETYPE`` to the language name and call ``Buffer#syntax``
(``BufferManager#open`` sets it from the file name, extension or ``#!``
line when the buffer sets none):

.. code-block:: crystal

   require "calamus"
   require "calamus/syntax"

   editor = Calamus::Editor.new
   buffer = editor.buffers.create("m.py", "def add(a, b):\n  total = a + b\n  total\n")
   buffer[Calamus::Options::FILETYPE] = "python"

   if syntax = buffer.syntax
     syntax.language.name # => "python"
     syntax.highlights(0...1).map { |h| {h.name, buffer.string(h.range)} }
     # => [{"keyword.function", "def"}, {"function", "add"},
     #     {"punctuation.bracket", "("}, {"variable.parameter", "a"}, …]
   end

``Buffer#syntax`` returns ``nil`` when ``FILETYPE`` is unset or names a
language without an installed grammar. Each call first parses the edits
made since the last one, so call it whenever you need the syntax; between
edits it is cheap.

A parse longer than ``Options::PARSE_TIMEOUT`` (500 ms by default) stops
and keeps the previous trees; ``Syntax#current?`` is then ``false`` and the
next call continues.

Two events report changes:

``LanguageChange(buffer, language)``
   ``FILETYPE`` named another language since the last call; *language* is
   ``nil`` when the buffer has no syntax anymore.

``SyntaxUpdate(buffer, lines)``
   The syntax of *lines* (sorted, disjoint, exclusive line ranges) may have
   changed: redraw their highlights.

.. code-block:: crystal

   editor.hooks.on(Calamus::SyntaxUpdate) { |event| redraw(event.buffer, event.lines) }

Querying the syntax
===================

Examples use the buffer above plus ``"\ndef sub(x):\n  x\n"``, with
folds, text objects, locals and indents queries installed.

``highlights(lines) : Array(Highlight)``
   The highlighted ranges of *lines*, sorted and disjoint; text without a
   capture has none. ``Highlight#range`` is an exclusive ``Coord`` range,
   ``Highlight#name`` the capture name.

``folds : Array(Range(LineCount, LineCount))``
   The foldable line ranges, outer first: ``[0...3, 4...6]``.

``indent(line, width: 4, tabstop: 8) : Int32?``
   The indentation column the indents query gives *line*, or ``nil`` to
   keep the current one.

``text_objects(kind, inner: false) : Array(Range(Coord, Coord))``
   The ranges of the ``@<kind>.outer`` / ``@<kind>.around`` captures, or
   ``.inner`` / ``.inside`` with *inner*: ``text_objects("parameter",
   inner: true)`` gives the ranges of ``a``, ``b`` and ``x``.

``node(from, to = from, named: false) : SyntaxNode?``
   The smallest node holding the text from *from* to *to*, in the deepest
   language layer there.

``enclosing_node``, ``child_nodes``, ``sibling_node(backward:)``
   Navigate from the node of a range.

``definition(coord) : LocalDefinition?``
   The definition of the symbol at *coord*: ``definition(Coord.new(2, 2))``
   gives name ``"total"``, kind ``"var"``, node at ``{1, 2}``.
   ``definitions(coord)`` returns all of them, innermost first.

``references(coord) : Array(SyntaxNode)?``
   The references of the symbol at *coord* in its scope, or ``nil`` without
   a locals query.

``root``, ``layer(from, to)``, ``layers(from, to)``, ``each_layer``
   The language layers: the root language and the injected ones.

``SyntaxNode`` is a value tied to its tree: ``type``, ``named?``,
``error?``, ``has_error?``, ``begin``, ``end``, ``range``, ``text``,
``selection``, ``parent``, ``children(named:)``, ``field(name)``,
``field_name``. Use nodes before the next ``Buffer#syntax`` call reparses.

Injections
----------

Injected languages (JavaScript in HTML, SQL in strings, …) are parsed as
child ``SyntaxLayer``\ s. Injections queries name languages directly or
through the ``injection-regex`` of tree-sitter language configurations,
which are empty until set:

.. code-block:: crystal

   Calamus::SyntaxLanguage.configurations =
     TreeSitter::LanguageConfiguration.load("tree-sitter-javascript")

Registering a language
----------------------

A grammar that is not installed under its name can be registered:

.. code-block:: crystal

   grammar = TreeSitter::Language.load("python")
   Calamus::SyntaxLanguage.register(Calamus::SyntaxLanguage.new("py3", grammar))

   buffer[Calamus::Options::FILETYPE] = "py3"

Queries are looked up under the registered name (``<directory>/py3/``), not
the grammar's. ``SyntaxLanguage.new(name, grammar, directories)`` takes its
own query directories, defaulting to a copy of
``SyntaxLanguage.directories``.
``SyntaxLanguage#query(kind)`` returns the compiled ``LanguageQuery``, for
running your own captures with ``each_capture`` and ``each_match``.

Node actions
============

These actions need ``require "calamus/syntax"`` and raise ``ActionError``
(``no syntax tree for this buffer``) when ``Buffer#syntax`` is ``nil``. All
take *named* (``true`` by default) to skip anonymous nodes such as
punctuation.

``SelectNode.new(named = true)``
   Selects the smallest node around each selection.

``ExpandNode.new(count = 1, named = true)``, ``ShrinkNode.new(count = 1, named = true)``
   Selects the parent node, or goes back down to the node selected before.

``SelectChildren.new(named = true)``
   Selects the children of each selected node.

``SelectSibling.new(backward = false, count = 1, named = true, extend = false)``
   Selects the next or previous sibling node.

``SelectMatchingNode.new(extend = false)``
   Selects the other end of the bracket-like node pair.

``SelectTextObject.new(kind, inner = false, extend = false)``
   Selects the text object of *kind* around each selection.

``GotoTextObject.new(kind, inner = false, backward = false, count = 1, extend = false)``
   Selects the next or previous text object of *kind*.

``SelectReferences.new``
   Selects every reference of the symbol under the main cursor; raises
   ``ActionError`` (``no symbol under the cursor``) without one.

``DeleteNode.new(register = '"', yank = true, named = true)``
   Deletes the selected nodes with their separators, yanking them.

``RaiseNode.new(count = 1, named = true)``
   Replaces the parent node with the selected node.

``SwapNode.new(backward = false, count = 1, named = true)``
   Swaps the selected node with its next or previous sibling:
   ``def add(a, b)`` with ``a`` selected becomes ``def add(b, a)``.

``IndentByTree.new(empty_lines = false)``
   Reindents the selected lines by ``Syntax#indent`` with
   ``Options::INDENTWIDTH`` and ``Options::TABSTOP``, like vim ``=``.

.. code-block:: crystal

   view = editor.open_view(buffer)
   view.selections = Calamus::SelectionList.parse(buffer, "2.11,2.11") # on "a"
   view.run(Calamus::Actions::SelectNode.new)
   view.run(Calamus::Actions::ExpandNode.new)
   view.selections.describe # => "2.11,2.15", the "a + b" expression

   view.selections = Calamus::SelectionList.parse(buffer, "2.3,2.3") # on "total"
   view.run(Calamus::Actions::SelectReferences.new)
   view.selections.describe # => "2.3,2.7 3.3,3.7"

   view.run(Calamus::Actions::SelectTextObject.new("function"))
   view.selections.describe # => "1.1,3.7"

Local completion
================

``Completers::Locals`` completes the word before the main cursor with the
local definitions visible there, inner scopes first, each with its
definition kind as candidate info. It needs a locals query:

.. code-block:: crystal

   buffer[Calamus::Options::COMPLETERS] = {
     Calamus::Completers::Locals.new,
     Calamus::Completers::Words.new,
   }

Diagnostics, outline and selection ranges
=========================================

``Syntax#diagnostics(syntax_errors: :error)`` returns ``SyntaxDiagnostic``
records (range, ``TreeSitter::Diagnostic::Severity``, message) for every
layer, sorted: a syntax error per missing node and innermost ``ERROR`` node
(none with ``syntax_errors: nil``), then the captures of ``diagnostics.scm``
(``@diagnostic.error``, ``.warning``, ``.information``, ``.hint``, with
``(#set! message "...")``). Reparse with ``Buffer#syntax`` and listen to
``SyntaxUpdate`` to refresh them.

``Syntax#symbols`` returns the root layer's outline: ``SyntaxSymbol``
(name, kind, range, name range, children) from ``tags.scm`` definitions,
else from ``locals.scm`` definitions without parameters, imports and labels.

``Syntax#selection_ranges(coord)`` returns the ranges of the named node at
*coord* and its ancestors, innermost first.

Across files
============

``Editor#syntax_index`` is a ``SyntaxIndex`` over the editor's buffers with
a syntax tree (their unsaved text) and the files below ``#roots`` (none by
default; hidden and ``node_modules`` directories skipped, files reread when
modified). Locations are ``SyntaxLocation(path, range)``; *path* is a
buffer name (its path for a file buffer) or a file path.

- ``#definitions(buffer, coord)``: the local definition, else every tags
  definition of the name.
- ``#references(buffer, coord, definitions: true)``: every occurrence.
- ``#hover(buffer, coord)``: ``TreeSitter::Index::Hover`` (language, first
  line, documentation comment) per definition.
- ``#symbols(query)``: ``{name, kind, location}`` of definitions matching
  the characters of *query* in order, ignoring case.
- ``#callers(buffer, coord)`` and ``#callees(buffer, coord)``:
  ``SyntaxCall(name, definition, calls)`` from ``@reference.call`` tags.
- ``#rename_range(buffer, coord)`` and ``#rename(buffer, coord, name)``:
  the ranges to replace, by path.

Local names stay in their buffer; tags names match across files by text,
so a rename reaches unrelated definitions of the same name.

``Actions::GotoDefinition`` switches the view to the first definition
(opening its file, pushing a jump) and raises ``ActionError`` "no definition
found". ``Actions::Rename.new(name)`` applies ``#rename`` to every buffer,
opening files, each other buffer in its own undo step.
