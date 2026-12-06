============================
Registers, macros and jumps
============================

Registers
=========

A register is a named list of strings, one per selection. ``Yank``,
``Delete`` and ``Change`` fill one, ``Paste`` and ``InsertRegister`` read
one, searches keep their patterns in one.

.. code-block:: crystal

   editor = Calamus::Editor.new
   buffer = editor.buffers.create("s", "alpha beta\ngamma\n")
   view = editor.open_view(buffer)

   view.run(
     Calamus::Actions::SelectWord.new(:next_start),
     Calamus::Actions::Yank.new('a'),
   )
   view.register('a') # => ["alpha "]
   view.run(
     Calamus::Actions::Goto.new(:line_end),
     Calamus::Actions::Paste.new(:append, 'a'),
   )
   buffer.to_s # => "alpha betaalpha \ngamma\n"

   view.set_register('b', ["x", "y"])

``View#register(name)`` reads a register as the view sees it, dynamic
registers included. ``View#set_register(name, values)`` sets it and fires
``RegisterModified``. Names are case-insensitive.

Each selection takes the value at its index; selections past the end take
the last value. An empty register reads as ``[""]``.

==========================  ==========  ==================================================
Register                    Kind        Holds
==========================  ==========  ==================================================
``a``–``z``                 static      anything; letters also hold macros and selections
``"``                       static      the default for yank, delete, change and paste
``^``                       static      the default for ``SaveSelections``
``@``                       static      the default macro
``/``                       history     search patterns, newest first
``|`` ``:`` ``\``           history     free for the application: shell commands,
                                        command lines, …
``_``                       null        nothing: discards what is set
``%``                       dynamic     the buffer name
``.``                       dynamic     the text of each selection
``#``                       dynamic     the index of each selection, from ``1``
``0``–``9``                 dynamic     capture groups of the last regex selection
==========================  ==========  ==================================================

History registers keep each distinct value set, newest first. Dynamic
registers are computed from the view: setting ``%``, ``.`` or ``#`` raises
``RegisterError`` (``register '%' is read-only``); setting ``0``–``9``
replaces the captures of the selections.

``Registers::NAMES`` maps Kakoune's long names (``"slash"``, ``"dquote"``,
``"pipe"``, ``"caret"``, ``"arobase"``, ``"percent"``, ``"dot"``,
``"hash"``, ``"underscore"``, ``"colon"``) to characters;
``Registers.resolve("slash")`` returns ``'/'`` and
``Registers.kind('/')`` returns ``Registers::Kind::History``. Unknown
names raise ``RegisterError`` (``no such register: '!'``).

``Editor#registers`` stores the static and history registers for all views:

.. code-block:: crystal

   editor.registers['/'] = ["foo"]
   editor.registers['/'] = ["bar"]
   editor.registers['/'].to_a  # => ["bar", "foo"]
   editor.registers.main('"', 5) # the value of selection 5

Setting a register through ``Editor#registers`` fires ``RegisterModified``
in the editor with *view* ``nil``.

Paste modes
-----------

``Paste.new(mode = :append, register = '"', count = 1, all = false)``

``PasteMode::Append``
   After each selection, or on the next line when every value is whole
   lines. Kakoune ``p``.

``PasteMode::Insert``
   Before each selection, or at the start of its line when every value is
   whole lines. Kakoune ``P``.

``PasteMode::Replace``
   In place of each selection. Kakoune ``R``.

With *all*, every value is pasted at every selection, and each pasted value
is selected (Kakoune ``<a-p>``).

Macros
======

A macro is the list of actions run in a view while recording, stored in
``Editor#macros`` under ``'@'`` or a letter:

.. code-block:: crystal

   buffer = editor.buffers.create("list", "a\nb\nc\n")
   view = editor.open_view(buffer)

   view.run(Calamus::Actions::ToggleMacroRecording.new('q'))
   view.recording # => 'q'
   view.run(
     Calamus::Actions::EnterInsert.new(:insert),
     Calamus::Actions::Type.new("- "),
     Calamus::Actions::ExitInsert.new,
     Calamus::Actions::MoveCursor.new(:down),
   )
   view.run(Calamus::Actions::ToggleMacroRecording.new('q'))

   view.run(Calamus::Actions::ReplayMacro.new('q', count: 2))
   buffer.to_s # => "- a\n- b\n- c\n"

Recording stores the actions themselves, so a recorded ``Search`` replays
its pattern. A completion is recorded as the erasures and typing it caused.

``ReplayMacro`` raises ``ActionError`` when the register holds no macro
(``register 'z' is empty``) or the macro runs itself (``recursive macros
call detected``); ``ToggleMacroRecording`` raises it for registers other
than ``'@'`` and letters.

Jumps
=====

Each view keeps a jump list of past selections, ``View#jumps``. Actions
that move far push the selections before they run: ``Goto``,
``GotoLine``, ``Search``, ``SelectMatches``, ``SplitMatches``,
``KeepMatching``, ``SwitchBuffer``, ``GotoLastBuffer`` and ``GotoFile``.
``PushJump`` pushes explicitly.

.. code-block:: crystal

   view.run(Calamus::Actions::Goto.new(:buffer_begin))
   view.run(Calamus::Actions::Goto.new(:buffer_end))
   view.run(Calamus::Actions::JumpBackward.new) # back at the start
   view.run(Calamus::Actions::JumpForward.new)  # at the end again

=================================  ===========  ==========================================
Action                             Kakoune      Does
=================================  ===========  ==========================================
``PushJump.new``                   ``<c-s>``    stores the selections in the jump list
``JumpBackward.new(count = 1)``    ``<c-o>``    moves back *count* positions
``JumpForward.new(count = 1)``     ``<c-i>``    moves forward *count* positions
=================================  ===========  ==========================================

``JumpBackward`` and ``JumpForward`` raise ``ActionError`` (``no previous
jump``, ``no next jump``) at the ends of the list. Jumps follow edits to
their buffers.

Saved selections
================

``SaveSelections`` stores the selections in ``'^'`` or a letter, and
``RestoreSelections`` brings them back, switching the view to their buffer;
both may combine with the current selections by a ``CombineMode``:

.. code-block:: crystal

   view.run(
     Calamus::Actions::Goto.new(:buffer_begin),
     Calamus::Actions::SaveSelections.new,
     Calamus::Actions::GotoLine.new(1),
     Calamus::Actions::RestoreSelections.new(combine: :append),
   )

``CombineMode``
   ``Append`` keeps both lists, merging overlaps; ``Union`` spans each
   pair; ``Intersect`` keeps what each pair shares; ``LeftmostCursor`` and
   ``RightmostCursor`` keep the selection whose cursor comes first or
   last; ``Longest`` and ``Shortest`` keep the longer or shorter one.

Restoring raises ``ActionError`` for a register that holds no selections,
and ``ArgumentError`` when the lists cannot combine (they differ in
length, except for ``Append``).
