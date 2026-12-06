module Calamus
  # The positions a view jumped from, as Kakoune's jump list, over any
  # number of buffers.
  #
  # `#push` the selections before a jump; `#backward` and `#forward` then
  # return earlier and later positions. Pushing after moving back drops the
  # later positions. Stored positions follow the edits of their buffer.
  #
  # ```
  # jumps = JumpList.new
  # jumps.push(list)
  # list.set([Selection.new(Coord.new(9, 0))])
  # if jump = jumps.backward(list)
  #   list.set(jump, jump.main_index) # back to the first position
  # end
  # ```
  class JumpList
    @jumps = [] of SelectionList

    # Returns the index of the current position in `#jumps`; it equals
    # `#jumps.size` when the view is past the last one.
    getter current_index : Int32 = 0

    # Returns the stored positions, oldest first.
    #
    # The view is read-only and must not be kept across a change to the list.
    def jumps : ArrayView(SelectionList)
      ArrayView.new(@jumps)
    end

    # Stores a copy of *jump* as the newest position and moves past it.
    # Positions after the current one, and any equal to *jump*, are dropped.
    #
    # *index*, when given, becomes the current position first; it must be
    # at most `#jumps.size`.
    def push(jump : SelectionList, index : Int? = nil) : Nil
      if index
        raise IndexError.new unless 0 <= index <= @jumps.size
        @current_index = index.to_i32
      end
      @jumps.truncate(0, @current_index + 1) if @current_index != @jumps.size
      @jumps.reject! { |stored| stored == jump }
      @jumps << jump.dup
      @current_index = @jumps.size
    end

    # Moves *count* positions forward and returns a copy of that position,
    # updated to its buffer's edits, or returns `nil` without moving when
    # there is none.
    def forward(count : Int = 1) : SelectionList?
      target = @current_index + count
      return nil if @current_index == @jumps.size || target >= @jumps.size
      @current_index = target.to_i32
      current_jump
    end

    # Moves *count* positions back from *current*, the view's selections,
    # and returns a copy of that position, updated to its buffer's edits.
    # Returns `nil` when there is none.
    #
    # *current* is pushed first unless it is the current position, so
    # `#forward` can return to it; that happens even when this returns `nil`.
    def backward(current : SelectionList, count : Int = 1) : SelectionList?
      push_current = @current_index == @jumps.size || @jumps[@current_index] != current
      push(current) if push_current
      steps = count + (push_current ? 1 : 0)
      return nil if @current_index - steps < 0
      @current_index = (@current_index - steps).to_i32
      current_jump
    end

    # Drops the positions in *buffer*, as when it is closed.
    def forget(buffer : Buffer) : Nil
      index = 0
      while index < @jumps.size
        if @jumps[index].buffer.same?(buffer)
          if index < @current_index
            @current_index -= 1
          elsif index == @current_index
            @current_index = @jumps.size - 1
          end
          @jumps.delete_at(index)
        else
          index += 1
        end
      end
    end

    def ==(other : JumpList) : Bool
      @current_index == other.current_index && @jumps == other.@jumps
    end

    private def current_jump : SelectionList
      jump = @jumps[@current_index]
      jump.update
      jump.dup
    end
  end
end
