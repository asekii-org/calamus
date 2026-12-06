===============
Getting started
===============

Installation
============

Add the shard to ``shard.yml`` and run ``shards install``:

.. code-block:: yaml

   dependencies:
     calamus:
       github: asekii-org/calamus

Calamus needs Crystal 1.22.0 or later. It depends on ``unicode_width``
and on ``treesitter``; the latter is only compiled into programs that
require the syntax layer, and then needs a C compiler to build the
tree-sitter runtime it vendors (see `Syntax <syntax.rst>`_).

Requiring
=========

.. code-block:: crystal

   require "calamus"          # buffers, selections, actions, registers, regex
   require "calamus/syntax"   # adds the tree-sitter layer on top

Everything lives in the ``Calamus`` module. The examples in these guides
spell it out; ``include Calamus`` shortens them.

The model
=========

An application builds three kinds of object:

``Editor``
   The headless editor. It owns the buffers (``Editor#buffers``), the
   registers shared by all views (``Editor#registers``) and the recorded
   macros (``Editor#macros``).

``Buffer``
   The text, as lines, with its undo tree, its change log, its file and
   its encoding.

``View``
   A place where a buffer is shown and edited: the buffer, its selections,
   the history of those selections and a jump list. Every Kakoune command
   runs on a view, as an ``Action`` passed to ``View#run``.

The three are also *scopes*: each holds option values and hook handlers,
and a view inherits from its buffer, which inherits from the editor (see
`Options and hooks <options_and_hooks.rst>`_).

A first edit
============

.. code-block:: crystal

   require "calamus"

   editor = Calamus::Editor.new
   buffer = editor.buffers.create("scratch", "hello world\nfoo bar\n")
   view = editor.open_view(buffer)

   view.run(
     Calamus::Actions::SelectWord.new(:next_start),
     Calamus::Actions::ChangeCase.new(:upper),
   )
   buffer.to_s              # => "HELLO world\nfoo bar\n"
   view.selections.describe # => "1.1,1.6"

   view.run(Calamus::Actions::Undo.new)
   buffer.to_s              # => "hello world\nfoo bar\n"

A view starts with one selection on the first character. ``SelectWord``
selects the word and the blank after it, like Kakoune's ``w``;
``ChangeCase`` upcases every selection, like ``~``. One ``View#run`` call
is one undo step, however many actions it runs.

Coordinates
===========

``Coord`` is a position in a buffer: a 0-based *line* and a 0-based *byte*
column within that line. Columns count UTF-8 bytes, not characters; the
buffer converts between bytes, characters and display columns
(``Buffer#char_next``, ``Buffer#column``, ``Buffer#column_length``).

Lines, counts and columns are distinct number types (``LineCount``,
``ByteCount``, ``CharCount``, ``ColumnCount``), so a byte column cannot be
mixed up with a display column. Integer literals convert to them where a
method takes one.

A ``Selection`` spans from an *anchor* to a *cursor*, **both included**,
while the edit methods of ``Buffer`` take ranges that **exclude** their
end:

.. code-block:: crystal

   buffer = Calamus::Buffer.new("abc\n")
   buffer.erase(Calamus::Coord.new(0, 0)...Calamus::Coord.new(0, 2))
   buffer.to_s # => "c\n"

Selection descriptions (``SelectionList#describe``, ``.parse``) use
Kakoune's 1-based ``line.column,line.column`` notation, anchor first.

Where to go next
================

* `Actions <actions.rst>`_ lists every command a view can run.
* `Buffers <buffers.rst>`_ covers editing the text directly, undo and
  files.
* `Selections <selections.rst>`_ covers editing through selections without
  a view.
