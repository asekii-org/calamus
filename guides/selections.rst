==========
Selections
==========

Calamus edits text the way Kakoune does: through a list of selections.
Every selection is edited at once, and selections follow the edits made
around them.

Selection
=========

A ``Selection`` spans a buffer from an *anchor* to a *cursor*, **both
ends included**. The cursor may come before the anchor; ``#min`` and
``#max`` order them, and ``#to_range`` turns the selection into the
exclusive range ``Buffer`` edits take.

.. code-block:: crystal

   sel = Calamus::Selection.new(Calamus::Coord.new(0, 4), Calamus::Coord.new(0, 0))
   sel.min       # => {0, 0}
   sel.max       # => {0, 4}

A selection made by a regex search also carries the text of the match
groups (``#captures``), which ``Actions::Paste`` and register ``0``–``9``
read.

SelectionList
=============

A ``SelectionList`` is the sorted, never empty list of selections of one
buffer, one of which is the *main* selection. ``View#selections`` is the
list a view edits.

.. code-block:: crystal

   list = Calamus::SelectionList.new(buffer, Calamus::Selection.new(Calamus::Coord.new(0, 0)))
   list = Calamus::SelectionList.new(buffer, [sel_a, sel_b], main_index: 0)

   list.main          # the main selection
   list.main_index    # its index
   list.size          # Indexable: list[0], list.each, ...
   list.contents      # => the text of each selection

Selections that overlap are merged when the list is built.

The description format
----------------------

``SelectionList#describe`` and ``.parse`` use Kakoune's notation: one
``anchor_line.anchor_column,cursor_line.cursor_column`` per selection,
counted from 1, separated by spaces, **main selection first**:

.. code-block:: crystal

   buffer = Calamus::Buffer.new("zero\none\n")
   list = Calamus::SelectionList.parse(buffer, "1.1,1.4 2.1,2.3")
   list.contents  # => ["zero", "one"]
   list.describe  # => "1.1,1.4 2.1,2.3"

Columns count bytes by default. ``column_type: ColumnType::Codepoint``
counts characters and ``ColumnType::DisplayColumn`` counts display columns
(with ``tabstop:`` for ``describe``). ``.parse`` raises ``ArgumentError``
for a malformed description or a position the buffer lacks.

Following edits
---------------

A list remembers the buffer ``#timestamp`` it was valid for.
``SelectionList#update`` moves it through the edits made since, merging
selections that come to overlap unless ``merge: false``. ``View#run``
updates the view's selections before each command, so direct buffer edits
between commands do not leave them stale.

Editing through selections
==========================

The edit methods of ``SelectionList`` work on every selection at once and
leave the list current. They are what the editing actions call, and can be
used without a view:

.. code-block:: crystal

   buffer = Calamus::Buffer.new("foo bar\n")
   list = Calamus::SelectionList.parse(buffer, "1.1,1.3 1.5,1.7")

   list.replace("x")        # each selection now covers "x"
   buffer.to_s              # => "x x\n"
   list.insert("<")         # insert at each cursor
   buffer.to_s              # => "<x <x\n"
   list.erase               # delete each selection's text
   buffer.to_s              # => "< <\n"

``#insert`` and ``#replace`` take one string, or one string per selection
(the last string serves any remaining selections). Other edits:

* text: ``#paste``, ``#paste_all`` (with a ``PasteMode``),
  ``#erase_at_cursors``, ``#erase_before_cursors``, ``#replace_chars``,
  ``#upcase``, ``#downcase``, ``#swap_case``, ``#rotate_contents``;
* lines: ``#indent``, ``#deindent``, ``#join_lines``, ``#align``,
  ``#tabs_to_spaces``, ``#spaces_to_tabs``, ``#copy_indent``,
  ``#add_empty_lines``, ``#copy_to_next_lines``;
* the selections themselves: ``#collapse``, ``#flip``, ``#trim``,
  ``#ensure_forward``, ``#merge_overlapping``, ``#merge_consecutive``,
  ``#duplicate``, ``#split_lines``, ``#select_boundaries``,
  ``#select_all``, ``#keep_only``, ``#delete_at``, ``#rotate_main``,
  ``#move_cursors``;
* searching: ``#search``, ``#search_next``, ``#keep_matching`` (see
  `Search and regex <search_and_regex.rst>`_);
* combining: ``#combine(other, mode)`` merges two lists of the same buffer
  by a ``CombineMode``: ``Append``, ``Union``, ``Intersect``,
  ``LeftmostCursor``, ``RightmostCursor``, ``Longest``, ``Shortest``.

Typing goes through an insert session: ``#begin_insert(mode)`` places the
cursors for an ``InsertMode`` and returns an ``InsertSession``; type with
``#insert`` and end with ``InsertSession#finish``. Views do this for you
(see `Insert mode and completion <insert_and_completion.rst>`_).

For edits of your own, ``#edit_each`` hands each selection, moved through
the edits of the earlier ones, to a block that edits the buffer and
returns the new selection:

.. code-block:: crystal

   buffer = Calamus::Buffer.new("a\nb\n")
   list = Calamus::SelectionList.parse(buffer, "1.1,1.1 2.1,2.1")
   list.edit_each do |sel, index|
     range = buffer.insert(sel.min, "#{index}:")
     Calamus::Selection.new(range.begin, buffer.char_prev(range.end))
   end
   buffer.to_s   # => "0:a\n1:b\n"
   list.contents # => ["0:", "1:"]

Each call must edit the buffer after the edits of earlier calls, unless
``may_append: true``.

Selectors
=========

The ``Selectors`` module holds the motions and text objects Kakoune's
normal mode uses, as functions of a buffer and a selection that return the
new selection, or ``nil`` when there is none:

.. code-block:: crystal

   Calamus::Selectors.to_next_word(buffer, sel)                # w
   Calamus::Selectors.to_char(buffer, sel, ')')                # f)
   Calamus::Selectors.word(buffer, sel, inner: true)           # <a-i>w
   Calamus::Selectors.argument(buffer, sel, side: :end)        # ]a
   Calamus::Selectors.matching(buffer, sel)                    # m

* motions: ``to_next_word``, ``to_next_word_end``, ``to_previous_word``,
  ``to_char``, ``to_line_begin``, ``to_line_end``, ``to_first_non_blank``,
  ``whole_lines``, ``trim_partial_lines``, ``matching``;
* text objects (``inner:``, ``side:`` an ``ObjectSide``, some ``count:``):
  ``word``, ``number``, ``sentence``, ``paragraph``, ``whitespaces``,
  ``indent``, ``argument``, ``surrounding``;
* on whole lists, returning ``Array(Selection)``: ``nested_words``,
  ``nested_numbers``, ``nested_sentences``, ``nested_paragraphs``,
  ``nested_whitespaces``, ``nested_arguments``, ``nested_indents``,
  ``nested_surroundings``, and the regex ``matches`` and ``split``.

``SelectionList#reselect`` applies a selector to every selection, in a
``SelectMode``: ``Replace`` (the default), ``Extend`` (grow each selection
to the result) or ``Append`` (add the result of the main selection):

.. code-block:: crystal

   list.reselect { |sel| Calamus::Selectors.to_next_word(list.buffer, sel) }
   list.reselect(:extend) { |sel| Calamus::Selectors.to_char(list.buffer, sel, ')') }

The block returns ``nil`` to drop a selection. When every selection is
dropped it raises ``NoSelectionsError`` and leaves the list as it was.

With ``require "calamus/syntax"``, ``Selectors`` also selects syntax nodes
and tree-sitter text objects (see `Syntax <syntax.rst>`_).

Selection history
=================

``View#history`` is a ``SelectionHistory``: a tree of the states of the
view's selections, so selection changes can be undone apart from text
changes (``Actions::UndoSelections``, Kakoune ``<a-u>``).
