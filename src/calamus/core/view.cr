module Calamus
  # A place where a buffer of an `Editor` is shown and edited: the buffer,
  # its selections and their history, and a jump list.
  #
  # Each view keeps the selections of every buffer it showed, so switching
  # back with `#buffer=` restores them, moved through the edits made
  # meanwhile. Its parent scope is its current buffer.
  #
  # ```
  # view = editor.open_view(editor.buffers.open("notes.txt"))
  # view.selections = Calamus::SelectionList.new(view.buffer, Calamus::Selection.new(Calamus::Coord.new(2)))
  # view.buffer = editor.buffers.create("scratch")
  # view.selections.main.cursor # => {0, 0}
  # ```
  #
  # Run `Action`s with `#run` to edit and move through the view the way
  # Kakoune's normal and insert modes do.
  class View < Scope
    # Returns the editor the view belongs to.
    getter editor : Editor

    # Returns the buffer the view shows.
    getter buffer : Buffer

    # Returns the selection history of the current buffer, which holds
    # `#selections`.
    getter history : SelectionHistory

    # Returns the positions the view jumped from, over all buffers.
    getter jumps : JumpList = JumpList.new

    # Returns the register macros are being recorded into, or `nil`.
    getter recording : Char? = nil

    # Returns the last object or character selection, which
    # `Actions::RepeatLastSelect` runs again.
    getter last_select : Action? = nil

    # Returns the actions of the last insertion, from the
    # `Actions::EnterInsert` that started it, which
    # `Actions::RepeatLastInsert` runs again.
    getter last_insert : Array(Action) = [] of Action

    @histories = {} of Buffer => SelectionHistory
    @depth = 0
    @recorded = [] of Action
    @replaying = [] of Char
    @insert : InsertSession? = nil
    @insert_recording = false
    @insert_repeating = false
    @completer : InsertCompleter? = nil
    @record_as : Array(Action)? = nil

    protected def initialize(@editor : Editor, @buffer : Buffer)
      @history = View.new_history(buffer)
      @histories[buffer] = @history
      @parent = buffer
    end

    # Returns the selections of the current buffer.
    def selections : SelectionList
      @history.selections
    end

    # Replaces the selections of the current buffer with *selections*.
    #
    # Raises `ArgumentError` when *selections* belong to another buffer.
    def selections=(selections : SelectionList) : SelectionList
      unless selections.buffer.same?(@buffer)
        raise ArgumentError.new("selections belong to another buffer")
      end
      @history.selections.assign(selections)
      selections
    end

    # Shows *buffer*, with the selections the view last had in it, or a
    # single selection at its start, ending the insertion in progress.
    #
    # Raises `ArgumentError` when the editor does not manage *buffer*.
    def buffer=(buffer : Buffer) : Buffer
      return buffer if buffer.same?(@buffer)
      unless buffer.parent.same?(@editor) && buffer.name
        raise ArgumentError.new("buffer is not managed by this editor")
      end

      end_insert
      history = @histories[buffer] ||= View.new_history(buffer)
      history.selections.update
      @history = history
      @buffer = buffer
      self.parent = buffer
      buffer
    end

    # Performs *action* on the view.
    #
    # The outermost run first moves the selections through edits made
    # since they were set, then the view fires `ActionPre` and `ActionPost`
    # around the action. When the outermost run ends, even by raising, the
    # buffer edits are committed as one undo group and the selections are
    # recorded in `#history`; in insert mode this waits until the insertion
    # ends, so it undoes as one change. An outermost action that does not
    # belong to insert mode (see `Action#insert_mode?`) first ends the
    # insertion with `Actions::ExitInsert`. While `#recording`, each outermost
    # action that does not raise is added to the macro, and during an
    # insertion to `#last_insert`.
    def run(action : Action) : Nil
      outermost = @depth.zero?
      run(Actions::ExitInsert.new) if outermost && @insert && !action.insert_mode?
      buffer = @buffer
      recording = @recording
      inserting = !@insert.nil?
      @record_as = nil if outermost
      @depth += 1
      begin
        selections.update if outermost
        run_hooks(ActionPre.new(self, action))
        action.call(self)
        run_hooks(ActionPost.new(self, action))
        record(action, recording, inserting) if outermost
      ensure
        @depth -= 1
        if outermost && @insert.nil?
          buffer.commit_undo_group
          @buffer.commit_undo_group unless @buffer.same?(buffer)
          @history.record
        end
      end
    end

    # :ditto:
    def run(*actions : Action) : Nil
      actions.each { |action| run(action) }
    end

    # Returns the mode of the insertion in progress, or `nil` outside
    # insert mode.
    def insert_mode : InsertMode?
      @insert.try &.mode
    end

    # Returns the completions of the insertion in progress, or `nil` when
    # there are none.
    def completion : Completion?
      @completer.try &.completion
    end

    # Returns the index of the candidate of `#completion` in place of the
    # completed text, or `nil` when none is.
    def selected_candidate : Int32?
      @completer.try &.selected
    end

    # Stores the current selections in `#jumps` as the newest position.
    def push_jump : Nil
      @jumps.push(selections)
    end

    # Returns the values of register *name*.
    #
    # The view computes the dynamic registers: `%` holds the buffer name,
    # `.` the text of each selection, `#` the selection numbers counted
    # from 1, and `0` to `9` the matching capture of each selection.
    # Raises `RegisterError` for an unknown register.
    def register(name : Char) : Indexable(String)
      case name
      when '%'      then {@buffer.name || ""}
      when '.'      then selections.contents
      when '#'      then Array.new(selections.size) { |index| (index + 1).to_s }
      when '0'..'9' then selections.map { |sel| sel.captures[name - '0']? || "" }
      else               @editor.registers[name]
      end
    end

    # Sets register *name* to *values* and fires `RegisterModified`.
    #
    # Setting a capture register `0` to `9` sets that capture of each
    # selection to the value at its index, or to the last value. Raises
    # `RegisterError` for an unknown register or for `%`, `.` and `#`.
    def set_register(name : Char, values : Indexable(String)) : Nil
      case name
      when '%', '.', '#'
        raise RegisterError.new("register '#{name}' is read-only")
      when '0'..'9'
        set_captures(name - '0', values)
      else
        @editor.registers.store(name, values)
      end
      run_hooks(RegisterModified.new(self, name.downcase))
    end

    # Returns the value of register *name* for the main selection, or the
    # newest value of a history register.
    protected def main_value(name : Char) : String
      return @editor.registers.main(name, selections.main_index) unless Registers.kind(name).try(&.dynamic?)
      values = register(name)
      values.empty? ? "" : values[Math.min(selections.main_index, values.size - 1)]
    end

    protected def last_select=(@last_select : Action?) : Action?
    end

    protected def start_recording(name : Char) : Nil
      @recording = name
      @recorded = [] of Action
    end

    protected def stop_recording : Nil
      if name = @recording
        @editor.macros[name] = @recorded
      end
      @recording = nil
    end

    protected def replaying(name : Char, & : ->) : Nil
      raise ActionError.new("recursive macros call detected") if @replaying.includes?(name)
      @replaying << name
      begin
        yield
      ensure
        @replaying.pop
      end
    end

    protected def begin_insert(mode : InsertMode, count : Int32) : Nil
      raise ActionError.new("already in insert mode") if @insert
      @insert = selections.begin_insert(mode, count)
      @completer = InsertCompleter.new(self)
      unless @insert_repeating
        @insert_recording = true
        @last_insert = [Actions::EnterInsert.new(mode, count)] of Action
      end
      run_hooks(InsertBegin.new(self, mode))
      run_hooks(InsertChar.new(self, '\n')) if mode.open_line_below? || mode.open_line_above?
    end

    # Ends the insertion in progress; outside `#run` it also commits its
    # undo group and records the selections.
    protected def end_insert : Nil
      return unless insert = @insert
      completer = @completer
      @completer = nil
      @insert = nil
      @insert_recording = false
      insert.finish
      if @depth.zero?
        @buffer.commit_undo_group
        @history.record
      end
      completer.try &.reset
      run_hooks(InsertEnd.new(self, insert.mode))
    end

    protected def check_inserting : Nil
      raise ActionError.new("not in insert mode") unless @insert
    end

    # Returns the completions of the insertion in progress.
    #
    # Raises `ActionError` outside insert mode.
    protected def completer : InsertCompleter
      @completer || raise ActionError.new("not in insert mode")
    end

    # Records *actions* in the macro and the last insertion in place of the
    # outermost action running.
    protected def record_as(actions : Array(Action)) : Nil
      @record_as = actions if @depth == 1
    end

    private def record(action : Action, recording : Char?, inserting : Bool) : Nil
      replacement = @record_as
      @record_as = nil
      if recording && @recording == recording
        replacement ? @recorded.concat(replacement) : @recorded << action
      end
      if inserting && @insert_recording
        replacement ? @last_insert.concat(replacement) : @last_insert << action
      end
    end

    protected def repeat_last_insert : Nil
      return if @last_insert.empty?
      if @insert || @insert_repeating
        raise ActionError.new("repeating last insert not available in this context")
      end
      @insert_repeating = true
      begin
        @last_insert.each { |action| run(action) }
      ensure
        end_insert
        @insert_repeating = false
      end
    end

    private def set_captures(index : Int32, values : Indexable(String)) : Nil
      list = selections
      changed = list.map_with_index do |sel, position|
        value = values.empty? ? "" : values[Math.min(position, values.size - 1)]
        captures = Array.new(Math.max(sel.captures.size, index + 1)) { |capture| sel.captures[capture]? || "" }
        captures[index] = value
        sel.with_captures(Selection.read_only(captures))
      end
      list.set(changed, list.main_index)
    end

    protected def self.new_history(buffer : Buffer) : SelectionHistory
      SelectionHistory.new(SelectionList.new(buffer, Selection.new(Coord.new)))
    end

    # Drops what the view keeps of *buffer*, moving to another buffer when
    # it shows *buffer*.
    protected def forget(buffer : Buffer) : Nil
      @jumps.forget(buffer)
      self.buffer = last_buffer || @editor.buffers.fallback if buffer.same?(@buffer)
      @histories.delete(buffer)
    end

    # Returns the nearest buffer other than the current one in the jump
    # list, looking forward from the current position first.
    protected def last_buffer : Buffer?
      jumps = @jumps.jumps
      current = @jumps.current_index
      (Math.max(current - 1, 0)...jumps.size).each do |index|
        buffer = jumps[index].buffer
        return buffer unless buffer.same?(@buffer)
      end
      (0...Math.min(current, jumps.size)).reverse_each do |index|
        buffer = jumps[index].buffer
        return buffer unless buffer.same?(@buffer)
      end
      nil
    end
  end
end
