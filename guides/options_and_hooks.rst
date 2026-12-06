=================
Options and hooks
=================

``Editor``, ``Buffer`` and ``View`` are scopes. Each holds option values
and event handlers, and inherits those of the scope above it: a view reads
the options of its buffer, the buffer those of the editor.

Options
=======

.. code-block:: crystal

   editor = Calamus::Editor.new
   buffer = editor.buffers.create("s", "a\tb\n")
   view = editor.open_view(buffer)

   editor[Calamus::Options::INDENTWIDTH] = 2
   buffer[Calamus::Options::INDENTWIDTH] = 0 # indent with tabs here
   view[Calamus::Options::INDENTWIDTH]       # => 0
   buffer.local?(Calamus::Options::INDENTWIDTH) # => true
   view.local?(Calamus::Options::INDENTWIDTH)   # => false

   buffer.unset(Calamus::Options::INDENTWIDTH)
   view[Calamus::Options::INDENTWIDTH] # => 2

``scope[option]`` reads the value set nearest to the scope, or the option's
default. ``scope[option] = value`` sets it in the scope, ``unset`` removes
it, and ``local?`` tells whether the scope sets it. List options take any
``Indexable`` of the element type or its subtypes:

.. code-block:: crystal

   editor[Calamus::Options::COMPLETERS] = {Calamus::Completers::Lines.new}

Scopes store values as given: do not mutate a value after setting it.

Built-in options
----------------

``TABSTOP`` = ``8``
   The width of a tab character, in columns.

``INDENTWIDTH`` = ``4``
   The width of one indentation level, in columns; ``0`` indents with tabs.
   Read by ``Indent``, ``Deindent`` and insert-mode indentation.

``EXTRA_WORD_CHARS`` = ``{'_'}``
   The characters besides letters and digits that make up words, for word
   motions and ``Completers::Words``.

``MATCHING_PAIRS`` = ``{'(', ')', '{', '}', '[', ']', '<', '>'}``
   The bracket pairs ``SelectMatching`` and ``SelectObject`` move between,
   each opening character followed by its closing one.

``ALIGNTAB`` = ``false``
   Whether ``Align`` pads with tabs before spaces.

``PATH`` = ``{"./", "%/", "/usr/include"}``
   The directories ``GotoFile`` and ``Completers::Filenames`` search, in
   order; ``"%/"`` stands for the directory of the buffer's file.

``IGNORED_FILES`` = ``Pattern.new(%q(^(\..*|.*\.(o|so|a))$))``
   The file names ``Completers::Filenames`` leaves out, or ``nil`` to keep
   all.

``COMPLETERS`` = ``{Completers::Filenames.new, Completers::Words.new(all_buffers: true)}``
   The completers ``UpdateCompletion`` tries in order.

``AUTOCOMPLETE`` = ``true``
   Whether ``UpdateCompletion`` runs ``COMPLETERS`` when no completer was
   asked for explicitly.

``STATIC_WORDS`` = ``[] of String``
   The words ``Completers::Words`` always offers.

``COMMENT_LINE`` = ``"#"``
   The token ``ToggleComment`` starts line comments with.

``COMMENT_BLOCK_BEGIN`` = ``""``
   The token ``ToggleComment(block: true)`` starts block comments with;
   ``""`` when the language has none.

``COMMENT_BLOCK_END`` = ``""``
   The token ``ToggleComment(block: true)`` ends block comments with.

``DISABLED_HOOKS`` = ``nil``
   The pattern of the hook groups that do not run, or ``nil`` to run all.

``FILETYPE`` = ``nil``
   The language ``Buffer#syntax`` parses the buffer as (``calamus/syntax``
   only).

``PARSE_TIMEOUT`` = ``500.milliseconds``
   How long ``Buffer#syntax`` may parse before keeping the previous trees
   (``calamus/syntax`` only).

All live in ``Calamus::Options``.

Custom options
--------------

Declare an option once, as a constant, with its name and default:

.. code-block:: crystal

   WRAP_WIDTH = Calamus::Option(Int32).new("wrap_width", 80)

   editor[WRAP_WIDTH] = 72
   view[WRAP_WIDTH] # => 72

Hooks
=====

An event is any value; its type selects the handlers. Running an event in a
scope runs the handlers of the scopes above it first: editor, then buffer,
then view.

.. code-block:: crystal

   record Saved, buffer : Calamus::Buffer

   editor.hooks.on(Saved, group: "lint") { |event| lint(event.buffer) }
   buffer.hooks.run(Saved.new(buffer))
   editor.hooks.remove("lint")

``Hooks#on(event_type, group: "", once: false, always: false) { |event| }``
adds a handler:

*group*
   names the handler for ``Hooks#remove(group)``,
   ``Hooks#remove(pattern)`` and ``Options::DISABLED_HOOKS``. Handlers
   without a group always run.

*once*
   removes the handler after it ran without raising.

*always*
   runs the handler inside ``Scope#without_hooks`` too.

``scope.without_hooks { }`` runs the block with the handlers of the scope
and those below it off, except *always* handlers:

.. code-block:: crystal

   buffer.without_hooks { buffer.insert(Calamus::Coord.new(0, 0), "x") }

A handler never runs for an event equal to one it is already handling, so
a handler that causes its own event does not recurse.

When handlers raise, the others still run; then ``Hooks#run`` raises
``HookError`` (``hook handler raised: boom``) with the exceptions in
``#errors``. The operation that fired the event has completed by then:
an option is set, an action performed.

Events
------

The editor fires these, in the scope given:

==========================  ========  ==================================================
Event                       Scope     Fired
==========================  ========  ==================================================
``BufferCreate``            buffer    after the editor started managing the buffer
``BufferNewFile``           buffer    after ``BufferManager#open`` bound it to a new
                                      file
``BufferOpenFile``          buffer    after ``BufferManager#open`` read its file
``BufferClose``             buffer    after ``BufferManager#delete`` removed it
``OptionChanged``           any       after ``#[]=`` or ``#unset`` changed a value
                                      (*scope*, *option*)
``ActionPre``               view      before ``View#run`` performs an action
``ActionPost``              view      after an action that did not raise
``RegisterModified``        view      after ``View#set_register``; in the editor with
                                      *view* ``nil`` after ``Editor#registers``
``InsertBegin``             view      after an insertion started (*mode*)
``InsertEnd``               view      after it ended (*mode*)
``InsertChar``              view      after typing *char*; ``'\n'`` after opening lines
``InsertDelete``            view      after erasing *char*
``InsertMove``              view      after moving the cursors (*motion*)
``InsertCompletionShow``    view      after a completer found completions
``InsertCompletionHide``    view      after completions were dropped, with the
                                      *ranges* a selected candidate replaced
``SyntaxUpdate``            buffer    after parsing: the syntax of *lines* may have
                                      changed (``calamus/syntax``)
``LanguageChange``          buffer    after ``Options::FILETYPE`` named another
                                      language (``calamus/syntax``)
==========================  ========  ==================================================

Every event carries the scope it concerns (``#buffer`` or ``#view``), so
one editor-level handler serves all buffers:

.. code-block:: crystal

   editor.hooks.on(Calamus::BufferCreate) do |event|
     event.buffer[Calamus::Options::INDENTWIDTH] = 2 if event.buffer.name.try &.ends_with?(".cr")
   end

   editor.hooks.on(Calamus::ActionPost) { |event| log(event.action) }
