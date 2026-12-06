module Calamus
  # :nodoc:
  # Maps coordinates across changes made in forward order, each one at or
  # after the end of the previous one.
  struct ForwardChangesTracker
    # Position of the last change in the current text.
    getter cur_pos : Coord = Coord.new
    # Position of the last change in the text before the changes.
    getter old_pos : Coord = Coord.new

    def update(change : Change) : Nil
      if change.insert?
        @old_pos = old_coord(change.begin)
        @cur_pos = change.end
      else
        @old_pos = old_coord(change.end)
        @cur_pos = change.begin
      end
    end

    # Applies the changes made to *buffer* since *timestamp* and returns the
    # buffer's current timestamp.
    def update(buffer : Buffer, timestamp : Int) : Int32
      buffer.changes_since(timestamp).each { |change| update(change) }
      buffer.timestamp
    end

    def old_coord(coord : Coord) : Coord
      pos_change = @cur_pos - @old_pos
      column = @cur_pos.line == coord.line ? coord.column - pos_change.column : coord.column
      Coord.new(coord.line - pos_change.line, column)
    end

    def new_coord(coord : Coord) : Coord
      pos_change = @cur_pos - @old_pos
      column = @old_pos.line == coord.line ? coord.column + pos_change.column : coord.column
      Coord.new(coord.line + pos_change.line, column)
    end

    # Coordinates inside erased text map to the end of the erasure.
    def new_coord_tolerant(coord : Coord) : Coord
      coord < @old_pos ? @cur_pos : new_coord(coord)
    end

    def relevant?(change : Change, old_coord : Coord) : Bool
      coord = new_coord_tolerant(old_coord)
      change.insert? ? change.begin <= coord : change.begin < coord
    end
  end

  class Buffer
    # Moves the coordinates in *ranges* to follow the changes made since
    # *timestamp*, so they keep addressing the same text.
    #
    # Elements are `Coord`s, `Range(Coord, Coord)`s or values of a type
    # whose `map_coords` yields each of its coordinates, smallest first, and
    # returns a copy built from the block's results. *ranges* must be sorted
    # by position, or this raises `ArgumentError`. A coordinate at an
    # insertion point moves after the inserted text; one inside erased text
    # moves to where the erasure started.
    def update_ranges(ranges : Indexable::Mutable, timestamp : Int) : Nil
      return if timestamp >= self.timestamp || ranges.empty?
      check_sorted(ranges)
      changes = changes_since(timestamp)
      start = 0
      while start < changes.size
        forward_end = forward_sorted_until(changes, start)
        backward_end = backward_sorted_until(changes, start)
        if forward_end >= backward_end
          update_forward(changes[start, forward_end - start], ranges)
          start = forward_end
        else
          update_backward(changes[start, backward_end - start], ranges)
          start = backward_end
        end
      end
    end

    # Replaces each range of *ranges* with the string of *strings* at the
    # same index, or the last one when *strings* is shorter, and sets each
    # range to the exclusive range of its new text.
    #
    # *ranges* must be sorted by position and must not overlap, or this
    # raises `ArgumentError` before changing anything. An empty *strings*
    # erases every range.
    def replace(ranges : Indexable::Mutable(Range(Coord, Coord)), strings : Indexable(String)) : Nil
      check_disjoint(ranges)
      tracker = ForwardChangesTracker.new
      stamp = timestamp
      ranges.each_index do |index|
        range = ranges[index]
        from = tracker.new_coord_tolerant(range.begin)
        to = tracker.new_coord_tolerant(range.end)
        to = char_next(to) unless range.excludes_end?
        content = strings.empty? ? "" : strings[Math.min(index, strings.size - 1)]
        ranges[index] = replace(from...to, content)
        stamp = tracker.update(self, stamp)
      end
    end

    private def check_sorted(ranges : Indexable) : Nil
      previous = first_coord(ranges.unsafe_fetch(0))
      (1...ranges.size).each do |index|
        coord = first_coord(ranges.unsafe_fetch(index))
        raise ArgumentError.new("ranges must be sorted by position") if coord < previous
        previous = coord
      end
    end

    private def check_disjoint(ranges : Indexable(Range(Coord, Coord))) : Nil
      (1...ranges.size).each do |index|
        previous = ranges.unsafe_fetch(index - 1)
        range = ranges.unsafe_fetch(index)
        separate = previous.excludes_end? ? range.begin >= previous.end : range.begin > previous.end
        raise ArgumentError.new("ranges must be sorted by position and must not overlap") unless separate
      end
    end

    private def first_coord(range) : Coord
      first = nil
      map_coords(range) do |coord|
        first ||= coord
        coord
      end
      first || raise ArgumentError.new("an element of the ranges has no coordinates")
    end

    # Returns the index after the run of changes starting at *start* where
    # each change begins at or after the end of the previous one.
    private def forward_sorted_until(changes : ArrayView(Change), start : Int32) : Int32
      current = start
      following = start + 1
      while following < changes.size
        previous = changes[current]
        reference = previous.insert? ? previous.end : previous.begin
        return following if changes[following].begin < reference
        current = following
        following += 1
      end
      changes.size
    end

    # Returns the index after the run of changes starting at *start* where
    # each change ends at or before the start of the previous one.
    private def backward_sorted_until(changes : ArrayView(Change), start : Int32) : Int32
      current = start
      following = start + 1
      while following < changes.size
        return following if changes[current].begin < changes[following].end
        current = following
        following += 1
      end
      changes.size
    end

    private def update_forward(changes : ArrayView(Change), ranges : Indexable::Mutable) : Nil
      tracker = ForwardChangesTracker.new
      change_index = 0
      first_begin = changes[0].begin
      range_index = (0...ranges.size).bsearch { |i| last_coord(ranges[i]) >= first_begin } || ranges.size
      while range_index < ranges.size
        ranges[range_index] = map_coords(ranges[range_index]) do |coord|
          while change_index < changes.size && tracker.relevant?(changes[change_index], coord)
            tracker.update(changes[change_index])
            change_index += 1
          end
          tracker.new_coord_tolerant(coord)
        end
        range_index += 1
      end
    end

    private def update_backward(changes : ArrayView(Change), ranges : Indexable::Mutable) : Nil
      tracker = ForwardChangesTracker.new
      change_index = changes.size - 1
      ranges.each_index do |range_index|
        ranges[range_index] = map_coords(ranges[range_index]) do |coord|
          while change_index >= 0
            original = changes[change_index]
            change = Change.new(original.type, tracker.new_coord(original.begin), tracker.new_coord(original.end))
            break unless tracker.relevant?(change, coord)
            tracker.update(change)
            change_index -= 1
          end
          tracker.new_coord_tolerant(coord)
        end
      end
    end

    private def map_coords(coord : Coord, & : Coord -> Coord) : Coord
      yield coord
    end

    private def map_coords(range : Range(Coord, Coord), & : Coord -> Coord) : Range(Coord, Coord)
      first = yield range.begin
      Range.new(first, yield(range.end), range.excludes_end?)
    end

    private def map_coords(range, & : Coord -> Coord)
      range.map_coords { |coord| yield coord }
    end

    private def last_coord(range) : Coord
      last = Coord.new
      map_coords(range) { |coord| last = coord }
      last
    end
  end
end
