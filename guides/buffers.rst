=======
Buffers
=======

A ``Buffer`` holds text as an array of lines, each ending with ``"\n"``.
It records every edit in an undo tree and in a change log, and knows the
file it was read from and how that file was encoded.

Creating buffers
================

.. code-block:: crystal

   Calamus::Buffer.new("one\ntwo\n")              # from a string
   Calamus::Buffer.new(["one\n", "two\n"])        # from lines
   Calamus::Buffer.decode(bytes)                  # from file contents
   Calamus::Buffer.read("notes.txt")              # from a file, bound to it

All constructors take ``read_only:`` and ``undo_enabled:``. ``.new`` also
takes the encoding to save with: ``eol_format:`` (``EolFormat::Lf`` or
``Crlf``), ``bom:`` (``ByteOrderMark::None`` or ``Utf8``) and
``final_eol:``. ``.decode`` and ``.read`` detect all three from the data.

In an editor, create buffers through ``Editor#buffers`` so they get a
unique name and the editor's hooks:

.. code-block:: crystal

   editor.buffers.create("scratch", "text\n")   # fires BufferCreate
   editor.buffers.open("src/main.cr")           # reuses the buffer bound to that file
   editor.buffers["scratch"]                    # look up by name ([]? for nil)
   editor.buffers.rename(buffer, "other")
   editor.buffers.delete(buffer)                # fires BufferClose

Creating or renaming to a name in use raises ``BufferError``
(``buffer name is already in use: 'name'``).

Lines and text
==============

``buffer[line]`` returns a line with its ``"\n"``; ``Buffer#line_count``
counts lines; ``Buffer#to_s`` returns the whole text. A buffer always ends
with a newline in memory, even when its file does not:

.. code-block:: crystal

   buffer = Calamus::Buffer.decode("a\nb")
   buffer[1]          # => "b\n"
   buffer.final_eol   # => Calamus::FinalEol::Missing
   buffer.encode      # => "a\nb"

``Buffer#encode`` (and ``#encode(io)``) produce the file bytes again: line
endings converted to ``#eol_format``, the byte order mark restored and the
final newline written according to ``#final_eol`` (``Present``,
``Missing``, or ``IfNotEmpty``).

``Buffer#string(range)`` returns the text of an exclusive ``Coord`` range.
Positions move with ``#char_next``, ``#char_prev``, ``#next``, ``#prev``,
``#advance``, and are checked with ``#valid?``, ``#clamp``, ``#bol?``,
``#eol?``, ``#end?``. ``Buffer#iterator_at`` returns a ``BufferIterator``
over the bytes of the buffer, across lines.

Editing
=======

Edits take exclusive ranges (``Range(Coord, Coord)``) and return where the result
lies:

.. code-block:: crystal

   buffer = Calamus::Buffer.new("one\ntwo\n")
   buffer.insert(Calamus::Coord.new(1, 0), "1.5\n")
   buffer.replace(Calamus::Coord.new(0, 0)...Calamus::Coord.new(0, 3), "ONE")
   buffer.erase(Calamus::Coord.new(1, 0)...Calamus::Coord.new(2, 0))
   buffer.to_s # => "ONE\ntwo\n"

``Buffer#replace`` also takes several ranges and one string per range, and
applies them in one pass.

Editing a read-only buffer raises ``ReadOnlyError`` (``buffer is
read-only``). ``Buffer#read_only=`` toggles the flag.

Most programs do not edit buffers directly: actions and ``SelectionList``
edit through selections and keep the selections in place (see
`Selections <selections.rst>`_).

Undo
====

Edits accumulate in a pending *undo group* until it is committed. Each
committed group becomes a state of the undo tree:

.. code-block:: crystal

   buffer.insert(Calamus::Coord.new(0, 0), "x")
   buffer.insert(Calamus::Coord.new(0, 1), "y")
   buffer.commit_undo_group   # both inserts undo together
   buffer.undo                # => true
   buffer.redo                # => true

* ``#undo(count)`` reverts committed states, committing pending edits
  first; it returns ``false`` at the initial state.
* ``#redo(count)`` reapplies undone states along the branch last taken; it
  returns ``false`` when there is nothing to redo.
* ``#move_to(id)`` moves to any state of the tree, across branches.
* ``#history`` lists the states (``HistoryNode``: ``#parent``,
  ``#redo_child``, ``#committed``, ``#undo_group``); ``#history_id`` is the
  current one.
* ``#modified?`` tells whether the text differs from the last saved or
  reloaded state.

``View#run`` commits once per outermost call, so one call undoes as one
step. Buffers created with ``undo_enabled: false`` keep no history.

Following changes
=================

Every edit advances ``Buffer#timestamp``. A consumer that cached
something about the text keeps the timestamp it saw and later asks what
changed since:

.. code-block:: crystal

   buffer = Calamus::Buffer.new("one\ntwo\n")
   seen = buffer.timestamp
   buffer.insert(Calamus::Coord.new(1, 0), "1.5\n")

   buffer.changes_since(seen)        # each Change: #type, #begin, #end
   buffer.line_modifications(seen)   # runs of changed lines
   buffer.modified_ranges(seen)      # Selections covering the new text

``LineModification`` reports *num_removed* lines at *old_line* replaced by
*num_added* lines at *new_line*; a line edited in place counts as removed
and added.

``Buffer#update_ranges(ranges, timestamp)`` moves an array of
``Range(Coord, Coord)`` or ``Selection`` through the changes, the way
selections follow edits:

.. code-block:: crystal

   ranges = [Calamus::Coord.new(1, 0)..Calamus::Coord.new(1, 2)]
   seen = buffer.timestamp
   buffer.insert(Calamus::Coord.new(0, 0), "zero\n")
   buffer.update_ranges(ranges, seen)
   ranges # => [{2, 0}..{2, 2}]

``LineRangeSet`` keeps a sorted set of line ranges that follows the
buffer's modifications by itself, such as the lines a cache is valid for:

.. code-block:: crystal

   set = Calamus::LineRangeSet.new(buffer)
   set.add_range(0...5) { }
   set.add_range(3...8) { |added| added } # yields 5...8
   set.to_a                               # => [0...8]

``Diff.compute`` returns the edit script between two sequences, as
``Diff::Step``s of ``Keep``, ``Add`` and ``Remove``.

Files
=====

``Buffer.read`` and ``BufferManager#open`` bind the buffer to a file
(``Buffer#path``, always absolute). ``Buffer#path=`` binds or unbinds one.

.. code-block:: crystal

   buffer = Calamus::Buffer.read("notes.txt")
   buffer.save                                  # to its own file
   buffer.save("copy.txt")                      # elsewhere; refuses to overwrite
   buffer.save("copy.txt", force: true)         # overwrite
   buffer.save(method: :replace, sync: true)    # atomic rename, fsync

``WriteMethod::Overwrite`` (the default) truncates the existing file and
writes into it, keeping its identity, links and ownership.
``WriteMethod::Replace`` writes a new file next to it and renames it over
the original, so the file is never seen half written. *sync* returns only
once the data reached the disk. *force* also writes a file that lacks
write permission, restoring its permissions afterwards.

Saving to the buffer's own file marks it as saved (``#modified?`` becomes
``false``); saving elsewhere neither marks it nor rebinds it.

``Buffer#save`` raises:

* ``ArgumentError`` (``cannot save a buffer without a path``) when no path
  is given and the buffer has none;
* ``ReadOnlyError`` when saving a read-only buffer to its own file;
* ``File::AlreadyExistsError`` when *path* is another existing file and
  *force* is not set;
* ``File::Error`` when writing fails.

Reloading
---------

* ``Buffer#changed_on_disk?`` is ``true`` when the file changed since the
  buffer last read, saved or ignored it. A changed modification time with
  the same contents counts as unchanged.
* ``Buffer#reload`` replaces the text with the file's.
* ``Buffer#reload(text)`` replaces the text with *text*, optionally with a
  new ``bom:``, ``eol_format:`` and ``final_eol:``.
* ``Buffer#ignore_disk_changes`` keeps the buffer's text and records the
  file's current state.

With undo enabled, a reload is a minimal line diff that undoes as one
state, so selections and caches keep their place in unchanged lines.
Without undo, the history is cleared.
