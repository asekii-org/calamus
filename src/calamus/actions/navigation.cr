module Calamus::Actions
  # The places `Goto` moves to.
  enum GotoTarget
    # The start of the buffer: Kakoune `gg` and `gk`.
    BufferBegin
    # The start of the last line: Kakoune `gj`.
    LastLine
    # The last character of the buffer: Kakoune `ge`.
    BufferEnd
    # The start of each cursor's line: Kakoune `gh`.
    LineBegin
    # The end of each cursor's line: Kakoune `gl`.
    LineEnd
    # The first non-blank character of each cursor's line: Kakoune `gi`.
    FirstNonBlank
    # The position of the last edit: Kakoune `g.`.
    LastModification
  end

  # Selects each match of *pattern* after each selection, or before it when
  # *backward* is true, the *count*th one, or extends to it.
  #
  # Without *pattern* it searches for the pattern in *register*; with one
  # it stores it there. Kakoune `/` `?`, and `alt-/` `alt-?` to extend.
  # Raises `ActionError` when there is no pattern and `NoSelectionsError`
  # when extending wraps around every selection.
  record Search < Action, pattern : Pattern? = nil, register : Char = '/', backward : Bool = false,
    extend : Bool = false, count : Int32 = 1 do
    def call(view : View) : Nil
      pattern = pattern_for(view, @pattern, @register)
      view.push_jump
      view.selections.search(pattern, extend: @extend, backward: @backward, count: times(@count))
    end
  end

  # Moves the main selection to the *count*th next match of the pattern in
  # *register*, or the previous one when *backward* is true, or adds it as
  # the main selection when *append* is true. Kakoune `n` `alt-n`, and `N`
  # `alt-N` to append.
  #
  # Raises `ActionError` when the register holds no pattern.
  record SearchNext < Action, register : Char = '/', append : Bool = false, backward : Bool = false,
    count : Int32 = 1 do
    def call(view : View) : Nil
      pattern = pattern_for(view, nil, @register)
      view.selections.search_next(pattern, append: @append, backward: @backward, count: times(@count))
    end
  end

  # Stores a pattern matching the text of the selections in *register*,
  # with word boundaries around words when *word_boundaries* is true.
  # Kakoune `*`, and `alt-*` without word boundaries.
  record UseSelectionAsPattern < Action, register : Char = '/', word_boundaries : Bool = true do
    def call(view : View) : Nil
      view.set_register(@register, {view.selections.search_pattern(word_boundaries: @word_boundaries)})
    end
  end

  # Selects every match of *pattern*, or of its capture *group*, inside the
  # selections. Kakoune `s`.
  #
  # Without *pattern* it uses the one in *register*; with one it stores it
  # there. Raises `ActionError` when there is no pattern and
  # `NoSelectionsError` when nothing matches.
  record SelectMatches < Action, pattern : Pattern? = nil, register : Char = '/', group : Int32 = 0 do
    def call(view : View) : Nil
      pattern = pattern_for(view, @pattern, @register)
      view.push_jump
      list = view.selections
      list.set(Selectors.matches(list, pattern, group: @group))
    end
  end

  # Splits the selections at the matches of *pattern*, or of its capture
  # *group*. Kakoune `S`.
  #
  # Takes *pattern* and raises like `SelectMatches`.
  record SplitMatches < Action, pattern : Pattern? = nil, register : Char = '/', group : Int32 = 0 do
    def call(view : View) : Nil
      pattern = pattern_for(view, @pattern, @register)
      view.push_jump
      list = view.selections
      list.set(Selectors.split(list, pattern, group: @group))
    end
  end

  # Keeps the selections that contain a match of *pattern*, or those that
  # do not when *invert* is true. Kakoune `alt-k`, and `alt-K` inverted.
  #
  # Takes *pattern* like `SelectMatches`. Raises `ActionError` when there
  # is no pattern and `NoSelectionsError` when no selection is kept.
  record KeepMatching < Action, pattern : Pattern? = nil, register : Char = '/', invert : Bool = false do
    def call(view : View) : Nil
      pattern = pattern_for(view, @pattern, @register)
      view.push_jump
      view.selections.keep_matching(pattern, invert: @invert)
    end
  end

  # Selects the start of *line*, counted from `0`, or extends every
  # selection to it. Kakoune `g` and `G` with a count.
  record GotoLine < Action, line : Int32, extend : Bool = false do
    def call(view : View) : Nil
      view.push_jump
      select_coord(view, Coord.new(Math.max(@line, 0)), @extend)
    end
  end

  # Selects *target*, or extends every selection to it. Kakoune `g`, and
  # `G` to extend.
  #
  # Raises `ActionError` for `GotoTarget::LastModification` when the buffer
  # was not edited.
  record Goto < Action, target : GotoTarget, extend : Bool = false do
    def call(view : View) : Nil
      buffer = view.buffer
      mode = select_mode(@extend)
      case @target
      in .line_begin?      then view.selections.reselect(mode) { |sel| Selectors.to_line_begin(buffer, sel, collapse: true) }
      in .line_end?        then view.selections.reselect(mode) { |sel| Selectors.to_line_end(buffer, sel, collapse: true) }
      in .first_non_blank? then view.selections.reselect(mode) { |sel| Selectors.to_first_non_blank(buffer, sel) }
      in .buffer_begin?, .last_line?, .buffer_end?, .last_modification?
        coord = coord(buffer)
        view.push_jump
        select_coord(view, coord, @extend)
      end
    end

    private def coord(buffer : Buffer) : Coord
      case @target
      when .last_line?  then Coord.new(buffer.line_count - 1)
      when .buffer_end? then buffer.back_coord
      when .last_modification?
        buffer.last_modification_coord || raise ActionError.new("no last modification position")
      else Coord.new
      end
    end
  end

  # Shows the buffer named *name*, pushing a jump when it is not the
  # current one. Kakoune `:buffer`.
  #
  # Raises `BufferError` when the editor has no such buffer.
  record SwitchBuffer < Action, name : String do
    def call(view : View) : Nil
      buffer = view.editor.buffers[@name]
      return if buffer.same?(view.buffer)
      view.push_jump
      view.buffer = buffer
    end
  end

  # Shows the buffer the view showed before the current one. Kakoune `ga`.
  #
  # Raises `ActionError` when there is none.
  record GotoLastBuffer < Action do
    def call(view : View) : Nil
      buffer = view.last_buffer || raise ActionError.new("no last buffer")
      view.push_jump
      view.buffer = buffer
    end
  end

  # Opens the file named by each selection and shows the one of the main
  # selection. Kakoune `gf`.
  #
  # Relative names are looked up in the directories of `Options::PATH`.
  # Raises `ActionError` when a name contains `'` or `\` or no such file
  # exists, and raises like `BufferManager#open`.
  record GotoFile < Action do
    private FORBIDDEN = {'\'', '\\', '\0'}

    def call(view : View) : Nil
      list = view.selections
      directories = view[Options::PATH]
      paths = list.contents.map { |name| find(view.buffer, name, directories) }
      main = nil
      paths.each_with_index do |path, index|
        buffer = view.editor.buffers.open(path)
        main = buffer if index == list.main_index
      end
      if main && !main.same?(view.buffer)
        view.push_jump
        view.buffer = main
      end
    end

    private def find(buffer : Buffer, name : String, directories : Indexable(String)) : String
      if name.each_char.any? { |char| FORBIDDEN.includes?(char) }
        raise ActionError.new("filename contains invalid characters: '#{name}'")
      end
      candidates(buffer, name, directories).find { |path| File.file?(path) } ||
        raise ActionError.new("unable to find file '#{name}'")
    end

    private def candidates(buffer : Buffer, name : String, directories : Indexable(String)) : Array(String)
      return [name] if name.starts_with?('/')
      return [Path.home.join(name[2..]).to_s] if name.starts_with?("~/")
      buffer_dir = buffer.path.try { |path| File.dirname(path) }
      directories.compact_map do |directory|
        directory = if directory.starts_with?("%/")
                      next unless buffer_dir
                      File.join(buffer_dir, directory[2..])
                    elsif directory.starts_with?("~/")
                      Path.home.join(directory[2..]).to_s
                    else
                      directory
                    end
        File.join(directory, name)
      end
    end
  end

  # Moves *count* positions forward in the jump list. Kakoune `ctrl-i`.
  #
  # Raises `ActionError` when there is no next position.
  record JumpForward < Action, count : Int32 = 1 do
    def call(view : View) : Nil
      jump = view.jumps.forward(times(@count)) || raise ActionError.new("no next jump")
      view.buffer = jump.buffer
      view.selections = jump
    end
  end

  # Moves *count* positions back in the jump list. Kakoune `ctrl-o`.
  #
  # Raises `ActionError` when there is no previous position.
  record JumpBackward < Action, count : Int32 = 1 do
    def call(view : View) : Nil
      jump = view.jumps.backward(view.selections, times(@count)) || raise ActionError.new("no previous jump")
      view.buffer = jump.buffer
      view.selections = jump
    end
  end

  # Stores the selections in the jump list. Kakoune `ctrl-s`.
  record PushJump < Action do
    def call(view : View) : Nil
      view.push_jump
    end
  end

  # Undoes the last *count* changes of the buffer, selecting what they
  # changed, or redoes them when *redo* is true. Kakoune `u`, and `U` to
  # redo.
  #
  # Raises `ActionError` when there is nothing left to undo or redo.
  record Undo < Action, count : Int32 = 1, redo : Bool = false do
    def call(view : View) : Nil
      buffer = view.buffer
      timestamp = buffer.timestamp
      done = @redo ? buffer.redo(times(@count)) : buffer.undo(times(@count))
      raise ActionError.new(@redo ? "nothing left to redo" : "nothing left to undo") unless done
      ranges = buffer.modified_ranges(timestamp)
      view.selections = SelectionList.new(buffer, ranges) unless ranges.empty?
    end
  end

  # Moves *count* states back through the undo history in the order they
  # were made, across branches, or forward when *forward* is true. Kakoune
  # `ctrl-k`, and `ctrl-j` forward.
  #
  # Raises `ActionError` when there is no such state.
  record MoveInHistory < Action, count : Int32 = 1, forward : Bool = false do
    def call(view : View) : Nil
      buffer = view.buffer
      buffer.commit_undo_group
      timestamp = buffer.timestamp
      id = buffer.history_id + (@forward ? times(@count) : -times(@count))
      unless buffer.move_to(id)
        raise ActionError.new("no such change: ##{id} (#{buffer.next_history_id - 1})")
      end
      ranges = buffer.modified_ranges(timestamp)
      view.selections = SelectionList.new(buffer, ranges) unless ranges.empty?
    end
  end

  # Moves the selections back *count* states in `View#history`, or
  # forward when *redo* is true. Kakoune `alt-u`, and `alt-U` to redo.
  #
  # Raises `ActionError` when there is no such state.
  record UndoSelections < Action, count : Int32 = 1, redo : Bool = false do
    def call(view : View) : Nil
      history = view.history
      done = @redo ? history.redo(times(@count)) : history.undo(times(@count))
      raise ActionError.new(@redo ? "no selection change to redo" : "no selection change to undo") unless done
    end
  end

  # Stores the selections in *register*, `'^'` or a letter, or the result
  # of *combine* with the selections stored there. Kakoune `Z`, and
  # `alt-Z` to combine.
  #
  # Raises `ActionError` for another register and when combining with a
  # register that holds no selections, and `ArgumentError` when they
  # cannot combine.
  record SaveSelections < Action, register : Char = '^', combine : CombineMode? = nil do
    def call(view : View) : Nil
      SaveSelections.check(@register)
      list = view.selections.dup
      if mode = @combine
        saved = SaveSelections.read(view, @register)
        saved.combine(list, mode)
        list = saved
      end
      view.set_register(@register, SaveSelections.write(list))
    end

    protected def self.check(register : Char) : Nil
      return if register == '^' || register.ascii_letter?
      raise ActionError.new("selections can only be saved to the '^' and alphabetic registers")
    end

    protected def self.write(list : SelectionList) : Array(String)
      # A header <buffer name>@<timestamp>@<main index>, then the
      # selections from the main one, in byte columns.
      [String.build { |io| io << list.buffer.name << '@' << list.timestamp << "@0" }] + list.describe.split(' ')
    end

    protected def self.read(view : View, register : Char) : SelectionList
      values = view.register(register)
      if values.size < 2
        raise ActionError.new("register '#{register}' does not contain a selections desc")
      end
      rest, _, main = values.first.rpartition('@')
      name, _, timestamp = rest.rpartition('@')
      timestamp = timestamp.to_i?
      main = main.to_i?
      raise ActionError.new("expected <buffer>@<timestamp>@main_index") if name.empty? || timestamp.nil? || main.nil?
      buffer = view.editor.buffers[name]
      SelectionList.parse(buffer, values.to_a[1..], timestamp: timestamp, main_index: main)
    end
  end

  # Sets the selections to those stored in *register* by `SaveSelections`,
  # showing their buffer, or to the result of *combine* with them. Kakoune
  # `z`, and `alt-z` to combine.
  #
  # Raises `ActionError` for a register that holds no selections, and
  # `ArgumentError` when they cannot combine.
  record RestoreSelections < Action, register : Char = '^', combine : CombineMode? = nil do
    def call(view : View) : Nil
      SaveSelections.check(@register)
      saved = SaveSelections.read(view, @register)
      if mode = @combine
        list = view.selections.dup
        list.combine(saved, mode)
        view.selections = list
      else
        view.buffer = saved.buffer
        view.selections = saved
      end
    end
  end

  # Starts recording the actions run in the view into the macro
  # *register*, `'@'` or a letter, or stops recording and stores them in
  # `Editor#macros`. Kakoune `Q`.
  #
  # Raises `ActionError` for another register.
  record ToggleMacroRecording < Action, register : Char = '@' do
    def call(view : View) : Nil
      return view.stop_recording if view.recording
      register = @register.downcase
      unless register == '@' || register.ascii_lowercase?
        raise ActionError.new("macros can only use the '@' and alphabetic registers")
      end
      view.start_recording(register)
    end
  end

  # Runs the macro in *register* *count* times. Kakoune `q`.
  #
  # Raises `ActionError` when the macro is empty or runs itself.
  record ReplayMacro < Action, register : Char = '@', count : Int32 = 1 do
    def call(view : View) : Nil
      register = @register.downcase
      actions = view.editor.macros[register]?
      raise ActionError.new("register '#{register}' is empty") if actions.nil? || actions.empty?
      view.replaying(register) do
        times(@count).times { actions.each { |action| view.run(action) } }
      end
    end
  end
end
