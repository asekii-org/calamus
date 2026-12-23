module Calamus
  # A span of a `Buffer` from an anchor to a cursor, both ends included.
  #
  # The cursor may come before the anchor. It also keeps the display column
  # vertical moves aim for; assigning a plain `Coord` to it clears that
  # column. A selection made by a regex match keeps the texts of its groups
  # while edits and moves change it.
  struct Selection
    private NO_CAPTURES = ArrayView(String).empty

    getter anchor : Coord
    getter cursor_and_target : CoordAndTarget

    # Returns the texts of the groups of the regex match that made this
    # selection, the whole match first, or an empty view.
    getter captures : ArrayView(String)

    # Creates a selection from *anchor* to *cursor*, or of the single
    # character at *anchor*, holding *captures*.
    def initialize(@anchor : Coord, cursor : Coord | CoordAndTarget = anchor, *, captures : Indexable(String) = NO_CAPTURES)
      @cursor_and_target = cursor.is_a?(Coord) ? CoordAndTarget.new(cursor) : cursor
      @captures = Selection.read_only(captures)
    end

    def cursor : Coord
      @cursor_and_target.coord
    end

    def anchor=(anchor : Coord)
      @anchor = anchor
    end

    def cursor=(cursor : Coord | CoordAndTarget)
      @cursor_and_target = cursor.is_a?(Coord) ? CoordAndTarget.new(cursor) : cursor
    end

    # Returns the earlier of `#anchor` and `#cursor`.
    def min : Coord
      @anchor <= cursor ? @anchor : cursor
    end

    # Returns the later of `#anchor` and `#cursor`.
    def max : Coord
      @anchor <= cursor ? cursor : @anchor
    end

    # Returns the inclusive range from `#min` to `#max`.
    #
    # `Buffer` methods taking a range cover the whole character at `#max`
    # with it.
    def to_range : Range(Coord, Coord)
      min..max
    end

    # Returns whether this selection and *other* share a character.
    def overlaps?(other : Selection) : Bool
      min <= other.min ? max >= other.min : min <= other.max
    end

    def to_s(io : IO) : Nil
      io << "Selection(" << @anchor << ", " << cursor << ')'
    end

    def inspect(io : IO) : Nil
      to_s(io)
    end

    # Returns a copy with *min* and *max* assigned to the ends that are
    # currently `#min` and `#max`, so the direction and the cursor's target
    # stay.
    protected def with_min_max(min : Coord, max : Coord) : Selection
      if @anchor <= cursor
        moved(min, cursor_at(max))
      else
        moved(max, cursor_at(min))
      end
    end

    # Yields `#min` then `#max` and returns a copy built from the results,
    # for `Buffer#update_ranges`.
    protected def map_coords(& : Coord -> Coord) : Selection
      if @anchor <= cursor
        anchor = yield @anchor
        moved(anchor, cursor_at(yield cursor))
      else
        moved_cursor = yield cursor
        moved(yield(@anchor), cursor_at(moved_cursor))
      end
    end

    # Returns a copy from *anchor* to *cursor* that keeps `#captures`.
    protected def moved(anchor : Coord, cursor : Coord | CoordAndTarget = anchor) : Selection
      Selection.new(anchor, cursor, captures: @captures)
    end

    # Returns a copy holding *captures*.
    protected def with_captures(captures : ArrayView(String)) : Selection
      Selection.new(@anchor, @cursor_and_target, captures: captures)
    end

    protected def self.read_only(captures : Indexable(String)) : ArrayView(String)
      return captures if captures.is_a?(ArrayView(String))
      return NO_CAPTURES if captures.empty?
      ArrayView.new(Array(String).new(captures.size) { |index| captures[index] })
    end

    private def cursor_at(coord : Coord) : CoordAndTarget
      CoordAndTarget.new(coord, @cursor_and_target.target, @cursor_and_target.display_target)
    end
  end
end
