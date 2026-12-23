module Calamus
  # A state in the undo tree of a `Buffer`, reached from its parent state by
  # applying its undo group.
  class HistoryNode
    # Returns the id of the state this one was reached from, or `nil` for the
    # initial state.
    getter parent : Int32?

    # Returns the id of the state `Buffer#redo` moves to, or `nil`.
    getter redo_child : Int32?

    # Returns when the state was committed.
    getter committed : Time

    protected setter redo_child : Int32?
    protected getter modifications : Array(Modification)

    protected def initialize(@parent : Int32?, @modifications : Array(Modification))
      @committed = Time.utc
    end

    # Returns the modifications that lead from the parent state to this one,
    # in the order they were made.
    def undo_group : ArrayView(Modification)
      ArrayView.new(@modifications)
    end
  end

  class Buffer
    # The id of the initial state of every buffer's history.
    FIRST_HISTORY_ID = 0

    # Returns the id of the current state in `#history`.
    getter history_id : Int32 = FIRST_HISTORY_ID

    @history = [HistoryNode.new(nil, NO_MODIFICATIONS)]
    @last_save_history_id : Int32 = FIRST_HISTORY_ID
    private UNSAVED_HISTORY_ID = -1
    @current_undo_group = [] of Modification

    # Returns the id the next committed state will get.
    def next_history_id : Int32
      @history.size
    end

    # Returns the undo tree, indexed by history id.
    #
    # The view is read-only and must not be kept across modifications.
    def history : ArrayView(HistoryNode)
      ArrayView.new(@history)
    end

    # Returns the modifications made since the last commit.
    #
    # The view is read-only and must not be kept across modifications.
    def current_undo_group : ArrayView(Modification)
      ArrayView.new(@current_undo_group)
    end

    # Records the modifications made since the last commit as a new state of
    # the history, so they undo together.
    def commit_undo_group : Nil
      return if !@undo_enabled || @current_undo_group.empty?
      id = @history.size
      @history << HistoryNode.new(@history_id, @current_undo_group)
      @current_undo_group = [] of Modification
      @history[@history_id].redo_child = id
      @history_id = id
    end

    # Reverts the last *count* committed states. Returns `false` when already
    # at the initial state.
    #
    # Pending modifications are committed first.
    def undo(count : Int = 1) : Bool
      check_writable
      commit_undo_group
      return false unless @history[@history_id].parent
      count.times do
        parent = @history[@history_id].parent
        break unless parent
        apply_inverse(@history[@history_id])
        @history_id = parent
      end
      true
    end

    # Reapplies *count* states that were undone. Returns `false` when there is
    # nothing to redo or modifications are pending.
    def redo(count : Int = 1) : Bool
      check_writable
      return false unless @history[@history_id].redo_child && @current_undo_group.empty?
      count.times do
        child = @history[@history_id].redo_child
        break unless child
        @history_id = child
        apply(@history[child])
      end
      true
    end

    # Moves to the state *id* of the history, undoing and redoing across
    # branches. Returns `false` when no such state exists.
    #
    # Pending modifications are committed first. Redo follows the path taken.
    def move_to(id : Int) : Bool
      return false unless 0 <= id < @history.size
      check_writable
      commit_undo_group

      ancestor, path = UndoTree.route(@history_id, id.to_i32) { |node_id| @history[node_id].parent }
      current = @history_id
      while current != ancestor
        node = @history[current]
        apply_inverse(node)
        current = node.parent.not_nil!
      end

      path.each do |node_id|
        node = @history[node_id]
        @history[node.parent.not_nil!].redo_child = node_id
        apply(node)
      end

      @history_id = id.to_i32
      true
    end

    # Returns `true` if the text differs from the last saved or reloaded
    # state.
    def modified? : Bool
      @history_id != @last_save_history_id || !@current_undo_group.empty?
    end

    # Marks the current state as saved, committing pending modifications.
    def notify_saved : Nil
      commit_undo_group unless @current_undo_group.empty?
      @last_save_history_id = @history_id
    end

    # Returns the coordinate of the last modification of the current state,
    # or `nil` at the initial state.
    def last_modification_coord : Coord?
      return nil if @history_id == FIRST_HISTORY_ID
      @history[@history_id].modifications.last.coord
    end

    # Replaces the text with *text*, split after each `'\n'`, and marks the
    # result as saved.
    #
    # With undo enabled the change is a minimal line diff that undoes as one
    # state; otherwise the history is cleared.
    def reload(text : String, *, bom : ByteOrderMark = @bom, eol_format : EolFormat = @eol_format,
               final_eol : FinalEol = @final_eol) : Nil
      reload_lines(Buffer.split_lines(text), bom, eol_format, final_eol)
    end

    # Replaces the text with *lines* and marks the result as saved.
    #
    # Raises `ArgumentError` like `.new` for invalid *lines*.
    def reload(lines : Array(String), *, bom : ByteOrderMark = @bom, eol_format : EolFormat = @eol_format,
               final_eol : FinalEol = @final_eol) : Nil
      reload_lines(lines.empty? ? [EOL] : Buffer.validate_lines(lines), bom, eol_format, final_eol)
    end

    private def reload_lines(lines : Array(String), bom : ByteOrderMark, eol_format : EolFormat,
                             final_eol : FinalEol) : Nil
      commit_undo_group
      if @undo_enabled
        apply_line_diff(lines)
      else
        @history_id = FIRST_HISTORY_ID
        @last_save_history_id = FIRST_HISTORY_ID
        @history = [HistoryNode.new(nil, NO_MODIFICATIONS)]
        @changes << Change.new(Change::Type::Erase, Coord.new, end_coord)
        @lines = lines
        @changes << Change.new(Change::Type::Insert, Coord.new, end_coord)
      end
      commit_undo_group
      @eol_format = eol_format
      @final_eol = final_eol
      @bom = bom
      @last_save_history_id = @history_id
    end

    # Turns the lines into *lines* in place, recording one modification per
    # added or removed line.
    private def apply_line_diff(lines : Array(String)) : Nil
      read = write = added = 0
      Diff.compute(@lines, lines).each do |step|
        length = step.length
        case step.op
        in .keep?
          if read != write
            length.times { |i| @lines[write + i] = @lines[read + i] }
          end
          write += length
          read += length
          added += length
        in .add?
          length.times do |i|
            @current_undo_group << Modification.new(Modification::Type::Insert, Coord.new(write + i), lines[added + i])
          end
          @changes << Change.new(Change::Type::Insert, Coord.new(write), Coord.new(write + length))
          if read != write
            count = Math.min(length, read - write)
            count.times { |i| @lines[write + i] = lines[added + i] }
            write += count
            added += count
            next if length == count
            length -= count
          end
          @lines[write, 0] = lines[added, length]
          write += length
          read += length
          added += length
        in .remove?
          (length - 1).downto(0) do |i|
            @current_undo_group << Modification.new(Modification::Type::Erase, Coord.new(write + i), @lines[read + i])
          end
          read += length
          @changes << Change.new(Change::Type::Erase, Coord.new(write), Coord.new(write + length))
        end
      end
      @lines.truncate(0, write)
    end

    private def record_modification(type : Modification::Type, coord : Coord, content : String) : Nil
      if @undo_enabled
        @current_undo_group << Modification.new(type, coord, content)
      else
        forget_history
      end
    end

    # An unrecorded modification invalidates every state but the current
    # text, so the history restarts there.
    private def forget_history : Nil
      @last_save_history_id = UNSAVED_HISTORY_ID
      return if @history.size == 1 && @current_undo_group.empty?
      @history = [HistoryNode.new(nil, NO_MODIFICATIONS)]
      @history_id = FIRST_HISTORY_ID
      @current_undo_group = [] of Modification
    end

    private def apply(node : HistoryNode) : Nil
      node.modifications.each { |modification| apply_modification(modification) }
    end

    private def apply_inverse(node : HistoryNode) : Nil
      node.modifications.reverse_each { |modification| apply_modification(modification.inverse) }
    end
  end
end
