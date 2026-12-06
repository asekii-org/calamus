=======
Actions
=======

An *action* is one Kakoune command, as a value. Actions live in
``Calamus::Actions`` and run on a view:

.. code-block:: crystal

   view.run(Calamus::Actions::SelectWholeLines.new)
   view.run(
     Calamus::Actions::MoveCursor.new(:down, 2, extend: true),
     Calamus::Actions::Delete.new,
   )

Each action is a ``record``: its fields are its arguments, with Kakoune's
defaults. Enum arguments accept symbols (``:down`` for
``Direction::Down``). Counts below 1 count as 1, and selection indices
count from 0. The documentation of each action names the Kakoune keys it
implements.

Running actions
===============

``View#run(*actions)`` runs actions in order. The outermost call:

* first moves the view's selections through any buffer edits made since
  they were set;
* fires ``ActionPre`` before and ``ActionPost`` after each action (not
  after one that raised);
* when it ends, even by raising, commits the buffer's edits as one undo
  step and records the selections in ``View#history``.

In insert mode the undo step waits until the insertion ends, so a whole
insertion undoes as one change. Running a non-insert action ends the
insertion first, as ``ExitInsert`` would.

Actions that cannot run raise ``ActionError`` with Kakoune's message, for
example ``nothing to paste`` or ``no search pattern``. Actions that would
leave no selection raise ``NoSelectionsError`` (``no selections
remaining``, ``no matches found: 'foo'``) and leave the selections as they
were. Editing a read-only buffer raises ``ReadOnlyError``.

Writing actions
===============

An action is any struct inheriting ``Calamus::Action`` that implements
``#call(view)``:

.. code-block:: crystal

   record Shout < Calamus::Action do
     def call(view : Calamus::View) : Nil
       view.run(Calamus::Actions::SelectWord.new(:next_start))
       view.selections.upcase
     end
   end

   view.run(Shout.new)

Nested ``View#run`` calls are part of the outer one: they fire their own
hooks but do not commit separately. Override ``#insert_mode?`` to return
``true`` for an action that types (so it does not end insert mode and is
recorded in ``View#last_insert``).

Actions are values compared by their fields, which lets macros record
them and hooks match them:

.. code-block:: crystal

   view.hooks.on(Calamus::ActionPost) do |event|
     puts "ran #{event.action}" if event.action.is_a?(Calamus::Actions::Delete)
   end

Reference
=========

Kakoune keys are given for orientation; the action documentation has the
exact mapping of each argument.

Moving and selecting
--------------------

================================  ==================================  =====================
Action                            Arguments                           Kakoune
================================  ==================================  =====================
``MoveCursor``                    *direction*, *count*, *extend*      ``h j k l``, ``H J K L``
``Goto``                          *target* ``GotoTarget``, *extend*   ``gg ge gj gh gl gi g.``
``GotoLine``                      *line* (0-based), *extend*          ``<n>g``
``SelectWord``                    *target* ``WordTarget``,            ``w e b``, ``<a-w>`` …
                                  *word_type*, *count*, *extend*
``SelectToChar``                  *char*, *count*, *inclusive*,       ``f t``, ``<a-f> <a-t>``
                                  *backward*, *extend*
``SelectToLineEnd``/``Begin``     *extend*                            ``<a-l> <a-h>``
``SelectWholeLines``                                                  ``x``
``TrimPartialLines``                                                  ``<a-x>``
``SelectMatching``                *backward*, *extend*                ``m``, ``<a-m>``
``SelectAll``                                                         ``%``
``SelectObject``                  *object* ``TextObject``, *inner*,   ``<a-i> <a-a> [ ] { }``
                                  *side*, *extend*, *nested*,
                                  *count*
``SelectSurrounding``             *opening*, *closing*, *inner*,      ``<a-i>( <a-a>c``
                                  *side*, *extend*, *nested*,
                                  *count*
``RepeatLastSelect``                                                  ``<a-.>``
================================  ==================================  =====================

``TextObject`` is ``Word``, ``BigWord``, ``Sentence``, ``Paragraph``,
``Whitespace``, ``Indent`` or ``Number``. ``SelectSurrounding`` takes a
character or a ``Pattern`` for each delimiter; the closing one defaults to
the opening one, or to its pair in ``Options::MATCHING_PAIRS``.

Shaping selections
------------------

================================  ==================================  =====================
Action                            Arguments                           Kakoune
================================  ==================================  =====================
``SplitLines``                    *count*                             ``<a-s>``
``SelectBoundaries``                                                  ``<a-S>``
``Trim``                                                              ``_``
``CopyToNextLines``               *count*, *backward*                 ``C``, ``<a-C>``
``Duplicate``                     *count*                             ``+``
``Collapse``                                                          ``;``
``Flip``                                                              ``<a-;>``
``EnsureForward``                                                     ``<a-:>``
``MergeConsecutive``                                                  ``<a-_>``
``MergeOverlapping``                                                  ``<a-+>``
``KeepSelection``                 *index* (main when nil)             ``,``
``RemoveSelection``               *index* (main when nil)             ``<a-,>``
``RotateSelections``              *count*, *backward*                 ``) (``
================================  ==================================  =====================

Editing
-------

================================  ==================================  =====================
Action                            Arguments                           Kakoune
================================  ==================================  =====================
``Delete``                        *register*, *yank*                  ``d``, ``<a-d>``
``Change``                        *register*, *yank*                  ``c``, ``<a-c>``
``Yank``                          *register*                          ``y``
``Paste``                         *mode* ``PasteMode``, *register*,   ``p P R``, ``<a-p>`` …
                                  *count*, *all*
``ReplaceChars``                  *char*                              ``r``
``ChangeCase``                    *to* ``Case``                       ``~``, ``<a-`>`` …
``Indent``                        *count*, *empty_lines*              ``>``, ``<a->>``
``Deindent``                      *count*, *partial*                  ``<``, ``<a-<>``
``JoinLines``                     *select_spaces*                     ``<a-j>``, ``<a-J>``
``Align``                                                             ``&``
``CopyIndent``                    *index*                             ``<a-&>``
``TabsToSpaces``                  *tabstop*                           ``@``
``SpacesToTabs``                  *tabstop*                           ``<a-@>``
``AddEmptyLines``                 *count*, *above*                    ``<a-o>``, ``<a-O>``
``RotateContents``                *group*, *backward*                 ``<a-)>``, ``<a-(>``
``ToggleComment``                 *block*                             ``comment-line``
================================  ==================================  =====================

Registers default to ``"`` for text. ``Indent``, ``Align`` and the tab
conversions read ``Options::INDENTWIDTH``, ``Options::TABSTOP`` and
``Options::ALIGNTAB``; ``ToggleComment`` reads ``Options::COMMENT_LINE``,
or ``COMMENT_BLOCK_BEGIN`` and ``COMMENT_BLOCK_END`` with *block*.

Insert mode
-----------

See `Insert mode and completion <insert_and_completion.rst>`_:
``EnterInsert``, ``Type``, ``EraseBefore``, ``EraseAfter``,
``MoveInsertCursor``, ``InsertRegister``, ``ExitInsert``,
``RepeatLastInsert``, ``CommitUndoGroup``, ``UpdateCompletion``,
``ExplicitComplete``, ``SelectCandidate``, ``ToggleAutoComplete``.

Search
------

See `Search and regex <search_and_regex.rst>`_: ``Search``,
``SearchNext``, ``SelectMatches``, ``SplitMatches``, ``KeepMatching``,
``UseSelectionAsPattern``.

History, jumps, buffers and macros
----------------------------------

See `Registers, macros and jumps <registers_macros_jumps.rst>`_:
``Undo``, ``MoveInHistory``, ``UndoSelections``, ``SaveSelections``,
``RestoreSelections``, ``PushJump``, ``JumpBackward``, ``JumpForward``,
``ToggleMacroRecording``, ``ReplayMacro``, ``SwitchBuffer``,
``GotoLastBuffer``, ``GotoFile``.

Syntax
------

With ``require "calamus/syntax"`` (see `Syntax <syntax.rst>`_):
``SelectNode``, ``ExpandNode``, ``ShrinkNode``, ``SelectChildren``,
``SelectSibling``, ``SelectMatchingNode``, ``SelectTextObject``,
``GotoTextObject``, ``SelectReferences``, ``DeleteNode``, ``RaiseNode``,
``SwapNode``, ``IndentByTree``.
