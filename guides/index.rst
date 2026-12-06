==============
Calamus guides
==============

Calamus is a headless text editing backend for Crystal, ported from
Kakoune. It holds the text, the selections and the history of an editor and
performs Kakoune's normal and insert mode operations on them; drawing,
key bindings and the command line are left to the application.

The guides build on each other. Read *Getting started* first; the others
can be read in any order.

Guides
======

`Getting started <getting_started.rst>`_
   Installing the shard, the editor/buffer/view model, coordinates and a
   first edit.

`Buffers <buffers.rst>`_
   Lines, edits, the undo tree, change tracking, file encodings, loading
   and saving.

`Selections <selections.rst>`_
   ``Selection``, ``SelectionList``, the selection description format,
   editing through selections and the ``Selectors`` functions.

`Actions <actions.rst>`_
   Running Kakoune's commands on a view, the catalogue of actions, errors
   and writing new actions.

`Insert mode and completion <insert_and_completion.rst>`_
   Insert sessions, insert events, the built-in completers and writing new
   ones.

`Search and regex <search_and_regex.rst>`_
   The ``Pattern`` regex dialect, matching forward and backward, and the
   search actions.

`Options and hooks <options_and_hooks.rst>`_
   Scopes, option inheritance, every built-in option, custom options,
   events and handlers.

`Registers, macros and jumps <registers_macros_jumps.rst>`_
   Register names and kinds, yanking and pasting, recording and replaying
   macros, the jump list and saved selections.

`Syntax <syntax.rst>`_
   The optional tree-sitter layer: grammars and queries, highlighting,
   folds, indentation, text objects, node motions and local completion.
