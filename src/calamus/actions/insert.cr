module Calamus
  # Fired in a view after an insertion started, with the selections ready
  # for typing.
  record InsertBegin, view : View, mode : InsertMode

  # Fired in a view after an insertion ended.
  record InsertEnd, view : View, mode : InsertMode

  # Fired in a view after typing *char* at each cursor, and with `'\n'`
  # after opening lines.
  record InsertChar, view : View, char : Char

  # Fired in a view after erasing *char*, the character before the main
  # cursor, before each cursor.
  record InsertDelete, view : View, char : Char

  # Fired in a view after moving its cursors in insert mode.
  record InsertMove, view : View, motion : Actions::InsertMotion

  module Actions
    # Where `MoveInsertCursor` moves the cursors.
    enum InsertMotion
      Left
      Right
      Up
      Down
      LineBegin
      LineEnd
    end

    # Starts an insertion in *mode*, opening *count* lines per selection
    # for `InsertMode::OpenLineBelow` and `InsertMode::OpenLineAbove`.
    # Kakoune `i`, `a`, `I`, `A`, `o` and `O`.
    #
    # Until `ExitInsert`, or the next action that does not belong to insert
    # mode, the edits of the actions run in the view undo as one change. Raises `ActionError` during an insertion and
    # `ReadOnlyError` for a read-only buffer.
    record EnterInsert < Action, mode : InsertMode = InsertMode::Insert, count : Int32 = 1 do
      def call(view : View) : Nil
        view.begin_insert(@mode, times(@count))
      end
    end

    # Ends the insertion, moving the cursors back onto the last typed
    # character after `InsertMode::Append`. Kakoune `<esc>` in insert mode.
    # Does nothing outside insert mode.
    #
    # `View#run` runs it before any action that does not belong to insert
    # mode.
    record ExitInsert < Action do
      def insert_mode? : Bool
        true
      end

      def call(view : View) : Nil
        view.end_insert
      end
    end

    # Stores the selected text in *register* unless *yank* is `false`,
    # then starts an insertion replacing the selections. Kakoune `c`, and
    # `alt-c` without yanking.
    record Change < Action, register : Char = '"', yank : Bool = true do
      def call(view : View) : Nil
        view.run(Yank.new(@register)) if @yank
        view.run(EnterInsert.new(InsertMode::Replace))
      end
    end

    # Runs `View#last_insert` again: the same insertion with the same
    # actions. Kakoune `.`.
    #
    # Does nothing before the first insertion; raises `ActionError` during
    # an insertion or its repetition.
    record RepeatLastInsert < Action do
      def call(view : View) : Nil
        view.repeat_last_insert
      end
    end

    # Types *text* at each cursor, firing `InsertChar` after each
    # character. Kakoune typing in insert mode.
    #
    # A selected completion candidate is kept and the completions dropped
    # first. Raises `ActionError` outside insert mode.
    record Type < Action, text : String do
      def insert_mode? : Bool
        true
      end

      def call(view : View) : Nil
        view.completer.try_accept
        @text.each_char do |char|
          view.selections.insert(char.to_s)
          view.run_hooks(InsertChar.new(view, char))
        end
      end
    end

    # Inserts the values of *register* at the cursors, each selection
    # taking the value at its index or the last one. Kakoune `ctrl-r` in
    # insert mode.
    #
    # A selected completion candidate is kept and the completions dropped
    # first. Raises `ActionError` outside insert mode.
    record InsertRegister < Action, register : Char do
      def insert_mode? : Bool
        true
      end

      def call(view : View) : Nil
        view.completer.try_accept
        view.selections.insert(view.register(@register))
      end
    end

    # Erases the character before each cursor not at the buffer start,
    # firing `InsertDelete`. Kakoune `<backspace>` in insert mode.
    #
    # Raises `ActionError` outside insert mode.
    record EraseBefore < Action do
      def insert_mode? : Bool
        true
      end

      def call(view : View) : Nil
        view.check_inserting
        list = view.selections
        buffer = view.buffer
        cursor = list.main.cursor
        erased = cursor == Coord.new ? nil : buffer.string(buffer.char_prev(cursor)...cursor)
        list.erase_before_cursors
        view.run_hooks(InsertDelete.new(view, erased[0])) if erased
      end
    end

    # Erases the character at each cursor. Kakoune `<del>` in insert mode.
    #
    # Raises `ActionError` outside insert mode.
    record EraseAfter < Action do
      def insert_mode? : Bool
        true
      end

      def call(view : View) : Nil
        view.check_inserting
        view.selections.erase_at_cursors
      end
    end

    # Moves each cursor by *count* characters or lines, or to its line
    # begin or end, collapsing the selections, and fires `InsertMove`.
    # Kakoune `<left>`, `<right>`, `<up>`, `<down>`, `<home>` and `<end>`
    # in insert mode. Moves by lines can end after the last character of a
    # line.
    #
    # Raises `ActionError` outside insert mode.
    record MoveInsertCursor < Action, motion : InsertMotion, count : Int32 = 1 do
      def insert_mode? : Bool
        true
      end

      def call(view : View) : Nil
        view.check_inserting
        list = view.selections
        count = times(@count)
        case @motion
        in .left?  then list.move_cursors(CharCount.new(-count))
        in .right? then list.move_cursors(CharCount.new(count))
        in .up?    then list.move_cursors(LineCount.new(-count), tabstop: view[Options::TABSTOP], line_end: true)
        in .down?  then list.move_cursors(LineCount.new(count), tabstop: view[Options::TABSTOP], line_end: true)
        in .line_begin?
          list.map! { |sel| Selection.new(Coord.new(sel.cursor.line)) }
        in .line_end?
          buffer = view.buffer
          list.map! do |sel|
            line = sel.cursor.line
            Selection.new(buffer.clamp(Coord.new(line, buffer.line_length(line))))
          end
        end
        view.run_hooks(InsertMove.new(view, @motion))
      end
    end

    # Commits the edits made so far as an undo step of their own. Kakoune
    # `ctrl-u` in insert mode.
    record CommitUndoGroup < Action do
      def insert_mode? : Bool
        true
      end

      def call(view : View) : Nil
        view.buffer.commit_undo_group
      end
    end

    # Recomputes the completions at the main cursor: with the completer
    # last asked for by `ExplicitComplete`, else with
    # `Options::COMPLETERS` while autocompletion is on. Kakoune completing
    # when typing pauses.
    #
    # Fires `InsertCompletionHide` for the completions it drops and
    # `InsertCompletionShow` when it finds new ones. Does nothing outside
    # insert mode, and is left out of macros and `View#last_insert`.
    record UpdateCompletion < Action do
      def insert_mode? : Bool
        true
      end

      def call(view : View) : Nil
        view.record_as([] of Action)
        return unless view.insert_mode
        view.completer.update
      end
    end

    # Completes the text before the main cursor with *completer*, which
    # the next `UpdateCompletion` tries first. Kakoune `ctrl-x` followed
    # by `f`, `w`, `W`, `l` or `L` in insert mode.
    #
    # Left out of macros and `View#last_insert`. Raises `ActionError`
    # outside insert mode.
    record ExplicitComplete < Action, completer : Completer do
      def insert_mode? : Bool
        true
      end

      def call(view : View) : Nil
        view.record_as([] of Action)
        view.completer.explicit(@completer)
      end
    end

    # Puts candidate *index* of `View#completion` in place of the completed
    # text at each cursor where the same text is, or the candidate *index*
    # places after the selected one when *relative*. Kakoune `ctrl-n` and
    # `ctrl-p` in insert mode.
    #
    # The index after the last candidate stands for the text as typed,
    # and indices wrap around. Computes the completions first when there
    # are none, and does nothing when no completer finds any. Macros and
    # `View#last_insert` hold the erasing and typing that make the same
    # edit. Raises `ActionError` outside insert mode.
    record SelectCandidate < Action, index : Int32 = 1, relative : Bool = true do
      def insert_mode? : Bool
        true
      end

      def call(view : View) : Nil
        view.record_as(view.completer.select(@index, @relative))
      end
    end

    # Turns completion with `Options::COMPLETERS` by `UpdateCompletion` off
    # or back on for the rest of the insertion, dropping the completions.
    # Kakoune `ctrl-o` in insert mode.
    #
    # Left out of macros and `View#last_insert`. Raises `ActionError`
    # outside insert mode.
    record ToggleAutoComplete < Action do
      def insert_mode? : Bool
        true
      end

      def call(view : View) : Nil
        view.record_as([] of Action)
        view.completer.toggle_autocomplete
      end
    end
  end
end
