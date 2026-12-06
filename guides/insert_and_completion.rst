==========================
Insert mode and completion
==========================

Typing happens in insert mode, as in Kakoune. A view enters it with
``Actions::EnterInsert`` (or ``Actions::Change``) and leaves it with
``Actions::ExitInsert``; in between, the insert actions type, erase and
move the cursors.

.. code-block:: crystal

   editor = Calamus::Editor.new
   view = editor.open_view(editor.buffers.create("s", "foobar foobaz\n"))

   view.run(
     Calamus::Actions::Goto.new(:line_end),
     Calamus::Actions::EnterInsert.new(:append),
     Calamus::Actions::Type.new(" fo"),
   )
   view.insert_mode # => Calamus::InsertMode::Append
   view.run(Calamus::Actions::ExitInsert.new)
   view.insert_mode # => nil

Entering insert mode
====================

``EnterInsert.new(mode, count)`` places the cursors by an ``InsertMode``:

=======================  ======================================  =========
Mode                     Cursors go                              Kakoune
=======================  ======================================  =========
``Insert``               before each selection                   ``i``
``Append``               after each selection                    ``a``
``Replace``              in place of each selection              ``c``
``InsertAtLineBegin``    at the first non-blank of each line     ``I``
``AppendAtLineEnd``      at the end of each line                 ``A``
``OpenLineBelow``        on *count* new lines below              ``o``
``OpenLineAbove``        on *count* new lines above              ``O``
=======================  ======================================  =========

``Change.new(register = '"', yank = true)`` yanks the selections, then
enters insert mode replacing them (Kakoune ``c``; ``<a-c>`` with
``yank: false``).

``EnterInsert`` raises ``ActionError`` during an insertion and
``ReadOnlyError`` on a read-only buffer.

Typing
======

============================  ==============================================
Action                        Does
============================  ==============================================
``Type.new(text)``            types *text* at each cursor
``EraseBefore``               erases the character before each cursor
``EraseAfter``                erases the character under each cursor
``MoveInsertCursor``          moves the cursors by an ``InsertMotion``:
                              ``Left``, ``Right``, ``Up``, ``Down``,
                              ``LineBegin``, ``LineEnd``; *count* times
``InsertRegister.new(name)``  types the contents of a register
``CommitUndoGroup``           ends the current undo step (Kakoune
                              ``<c-u>``)
============================  ==============================================

These raise ``ActionError`` outside insert mode.

The whole insertion is one undo step: ``View#run`` commits when the
insertion ends, not after each action. Running any action that does not
belong to insert mode ends the insertion first, as ``ExitInsert`` would.

``View#last_insert`` holds the actions of the last insertion, from the
``EnterInsert`` that began it; ``Actions::RepeatLastInsert`` runs them
again (Kakoune ``.``).

Insert events
-------------

The view fires these while inserting (see
`Options and hooks <options_and_hooks.rst>`_):

==========================  ====================================
Event                       Fired
==========================  ====================================
``InsertBegin``             when an insertion starts (*mode*)
``InsertEnd``               when it ends (*mode*)
``InsertChar``              after each typed character
``InsertDelete``            after each erased character
``InsertMove``              after each cursor move (*motion*)
``InsertCompletionShow``    after completions were found
``InsertCompletionHide``    after completions were dropped
==========================  ====================================

.. code-block:: crystal

   view.hooks.on(Calamus::InsertChar) { |event| print event.char }

Completion
==========

Completions are computed for the text before the main cursor, and only
when asked: run ``Actions::UpdateCompletion`` when typing pauses, as
Kakoune does after a short delay.

.. code-block:: crystal

   view.run(
     Calamus::Actions::Goto.new(:line_end),
     Calamus::Actions::EnterInsert.new(:append),
     Calamus::Actions::Type.new(" fo"),
     Calamus::Actions::UpdateCompletion.new,
   )
   view.completion.try &.candidates.map(&.text) # => ["foobar", "foobaz"]

   view.run(Calamus::Actions::SelectCandidate.new)
   view.buffer.to_s # => "foobar foobaz foobar\n"

``View#completion`` is the ``Completion`` in progress, or ``nil``: its
``#candidates`` (each a ``Completion::Candidate`` with ``#text`` and an
optional ``#info``, such as the buffer a word came from) and the
``#range`` of text they replace.

``UpdateCompletion``
   Recomputes the completions. Does nothing outside insert mode.

``SelectCandidate.new(index = 1, relative = true)``
   Puts a candidate in place of the completed text at each cursor where the
   same text is.

``ExplicitComplete.new(completer)``
   Completes with one completer, which the next ``UpdateCompletion`` tries
   first (Kakoune ``<c-x>f``, ``<c-x>w`` …).

``ToggleAutoComplete``
   Turns ``Options::COMPLETERS`` off or back on for the rest of the
   insertion (Kakoune ``<c-o>``).

``SelectCandidate`` moves by *index* from the selected candidate (``1``
next, ``-1`` previous, Kakoune ``<c-n>`` and ``<c-p>``), or to candidate
*index* when *relative* is ``false``. The index after the last candidate
stands for the text as typed. It computes the completions first when there
are none.

Typing on keeps a selected candidate and drops the completions. The
completion actions are left out of macros and ``View#last_insert``, which
record the edits instead.

Completers
----------

``Options::COMPLETERS`` lists the completers ``UpdateCompletion`` asks, in
order, while ``Options::AUTOCOMPLETE`` is on. The first that finds
candidates wins.

``Completers::Words.new(all_buffers = false)``
   Words of the buffer, or of every buffer, ranked as Kakoune ranks them.

``Completers::Lines.new(all_buffers = false)``
   Lines starting like the text before the cursor, leading blanks aside.

``Completers::Filenames.new(require_slash = true)``
   File names in the directories of ``Options::PATH``, or absolute paths
   when the text starts with ``/`` or ``~``. ``Options::IGNORED_FILES``
   leaves names out.

``Completers::Locals.new``
   Symbols in scope at the cursor, from the grammar's locals query (needs
   ``require "calamus/syntax"``).

The default is ``[Completers::Filenames.new, Completers::Words.new(all_buffers: true)]``.
``Options::EXTRA_WORD_CHARS`` adds characters to words;
``Options::STATIC_WORDS`` adds words that are always offered.

.. code-block:: crystal

   buffer[Calamus::Options::COMPLETERS] = [
     Calamus::Completers::Words.new, Calamus::Completers::Lines.new,
   ] of Calamus::Completer

Writing a completer
-------------------

A completer is a struct inheriting ``Calamus::Completer`` that implements
``#complete(view)``, returning a ``Completion`` or ``nil``:

.. code-block:: crystal

   record Emoji < Calamus::Completer do
     def complete(view : Calamus::View) : Calamus::Completion?
       cursor = view.selections.main.cursor
       return unless cursor.column > 0 &&
                     view.buffer[cursor.line].byte_at(cursor.column.to_i - 1) == ':'.ord
       candidate = Calamus::Completion::Candidate.new("🙂", "smile")
       Calamus::Completion.new([candidate], view.buffer.char_prev(cursor)...cursor)
     end
   end

   editor[Calamus::Options::COMPLETERS] = [Emoji.new, Calamus::Completers::Words.new] of Calamus::Completer

The range must end at the main cursor. Completers are values compared by
their fields.
