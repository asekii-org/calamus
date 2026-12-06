module Calamus
  # Raised when an operation would leave a `SelectionList` without selections.
  class NoSelectionsError < Exception
    def initialize(message : String = "no selections remaining")
      super(message)
    end
  end

  # How `SelectionList#describe` and `SelectionList.parse` count columns.
  enum ColumnType
    # Counts bytes.
    Byte
    # Counts codepoints.
    Codepoint
    # Counts display columns, with tabs reaching the next multiple of the
    # tabstop.
    DisplayColumn
  end

  # A sorted, non-empty list of `Selection`s in a `Buffer`, one of which is
  # the main selection.
  #
  # The list is valid at `#timestamp`. Indexing and iteration return the
  # selections as of that timestamp; call `#update` after editing the buffer
  # directly. Methods that edit the buffer or read its text update the list
  # first and leave it current. Selections are sorted by `Selection#min` and
  # may overlap until merged.
  class SelectionList
    include Indexable(Selection)

    getter buffer : Buffer
    getter timestamp : Int32
    @main_index : Int32

    @selections : Array(Selection)

    # Creates a list holding *selection*, valid at *timestamp*.
    #
    # Raises `ArgumentError` when *timestamp* is later than the buffer's, or
    # when *selection* lies outside the buffer at its current timestamp.
    def self.new(buffer : Buffer, selection : Selection, *, timestamp : Int = buffer.timestamp) : SelectionList
      new(buffer, [selection], timestamp: timestamp)
    end

    # Creates a list of *selections* with the one at *main_index* as main,
    # valid at *timestamp*.
    #
    # The selections are sorted. When *timestamp* is earlier than the
    # buffer's, they are also moved through the later edits and merged where
    # they overlap. Raises `ArgumentError` when *selections* is empty, when
    # *timestamp* is later than the buffer's, or when a selection lies
    # outside the buffer at its current timestamp, and `IndexError` when
    # *main_index* is out of range.
    def initialize(buffer : Buffer, selections : Indexable(Selection), *, main_index : Int = selections.size - 1, timestamp : Int = buffer.timestamp)
      list = SelectionList.copy(selections, main_index)
      unless 0 <= timestamp <= buffer.timestamp
        raise ArgumentError.new("invalid timestamp '#{timestamp}'")
      end
      @buffer = buffer
      @selections = list
      @main_index = main_index.to_i32
      @timestamp = timestamp.to_i32
      check(list) if @timestamp == buffer.timestamp
      sort_selections
      update
    end

    protected def initialize(@buffer : Buffer, @selections : Array(Selection), @main_index : Int32, @timestamp : Int32)
    end

    # Returns the list described by *descriptions*, as `#describe` writes
    # them, separated by whitespace.
    #
    # See `.parse(buffer, descriptions : Indexable(String))`.
    def self.parse(buffer : Buffer, descriptions : String, *, column_type : ColumnType = ColumnType::Byte, timestamp : Int = buffer.timestamp, main_index : Int = 0, tabstop : ColumnCount | Int = 8) : SelectionList
      parse(buffer, descriptions.split, column_type: column_type, timestamp: timestamp, main_index: main_index, tabstop: tabstop)
    end

    # Returns the list described by *descriptions*, each as `#describe`
    # writes one selection, with the one at *main_index* as main.
    #
    # The descriptions are valid at *timestamp*, which must be the buffer's
    # current one unless *column_type* is `ColumnType::Byte`; the selections
    # then follow the later edits. Byte coordinates past the buffer are
    # clamped and overlapping selections are merged. Raises `ArgumentError`
    # for a malformed description, a coordinate the buffer lacks, an invalid
    # *timestamp* or no descriptions, and `IndexError` when *main_index* is
    # out of range.
    def self.parse(buffer : Buffer, descriptions : Indexable(String), *, column_type : ColumnType = ColumnType::Byte, timestamp : Int = buffer.timestamp, main_index : Int = 0, tabstop : ColumnCount | Int = 8) : SelectionList
      current = timestamp == buffer.timestamp
      if (!column_type.byte? && !current) || !(0 <= timestamp <= buffer.timestamp)
        raise ArgumentError.new("invalid timestamp '#{timestamp}'")
      end
      selections = descriptions.map { |description| parse_selection(buffer, description, column_type, tabstop) }
      raise ArgumentError.new("empty selection description") if selections.empty?
      raise IndexError.new("invalid main selection index") unless 0 <= main_index < selections.size
      main = sort_selections(selections, main_index.to_i32)
      main = merge_selections(selections, main) { |a, b| a.overlaps?(b) }
      selections.map! { |sel| clamped(buffer, sel) } if current
      list = new(buffer, selections, main, timestamp.to_i32)
      list.update
      list
    end

    def size : Int32
      update
      @selections.size
    end

    # :nodoc:
    def unsafe_fetch(index : Int) : Selection
      update
      @selections.unsafe_fetch(index)
    end

    # Returns the main selection.
    def main : Selection
      update
      @selections.unsafe_fetch(@main_index)
    end

    # Returns the index of the main selection.
    def main_index : Int32
      update
      @main_index
    end

    # Makes the selection at *index* the main one.
    #
    # Raises `IndexError` when *index* is out of range.
    def main_index=(index : Int) : Int
      raise IndexError.new("invalid main selection index") unless 0 <= index < size
      @main_index = index.to_i32
      index
    end

    # Moves the selections through the edits made since `#timestamp` and
    # makes the list current.
    #
    # Selections are merged where they overlap unless *merge* is false.
    def update(merge : Bool = true) : Nil
      return if @timestamp == @buffer.timestamp
      @buffer.update_ranges(@selections, @timestamp)
      clamp_selections
      merge_overlaps if merge
      @timestamp = @buffer.timestamp
    end

    # Replaces the selections with *selections*, with the one at *main_index*
    # as main.
    #
    # The selections must be valid at the buffer's current timestamp; they
    # are sorted but not merged. Raises `ArgumentError`, leaving the list
    # unchanged, when *selections* is empty or a selection lies outside the
    # buffer, and `IndexError` when *main_index* is out of range.
    def set(selections : Indexable(Selection), main_index : Int = selections.size - 1) : Nil
      list = SelectionList.copy(selections, main_index)
      check(list)
      @selections = list
      @main_index = main_index.to_i32
      @timestamp = @buffer.timestamp
      sort_selections
    end

    # Replaces each selection with the block's result, then sorts the list
    # and merges overlapping selections.
    #
    # Raises `ArgumentError`, leaving the list unchanged, when a result lies
    # outside the buffer.
    def map!(& : Selection -> Selection) : self
      update
      list = @selections.map { |sel| yield sel }
      check(list)
      @selections = list
      sort_selections
      merge_overlaps
      self
    end

    # Removes the selection at *index* and returns it.
    #
    # When the main selection is removed, the next one becomes main, or the
    # new last one. Raises `IndexError` when *index* is out of range and
    # `NoSelectionsError` when it is the only selection.
    def delete_at(index : Int) : Selection
      raise IndexError.new("invalid selection index: #{index}") unless 0 <= index < size
      raise NoSelectionsError.new if size == 1
      selection = @selections.delete_at(index)
      @main_index -= 1 if index < @main_index || @main_index == size
      selection
    end

    # Merges selections that share a character.
    def merge_overlapping : Nil
      update
      merge_overlaps
    end

    # Merges selections that share a character or touch.
    def merge_consecutive : Nil
      update
      merge_selections { |a, b| @buffer.char_next(a.max) >= b.min }
    end

    # Replaces each selection, in order, with the block's result for it and
    # its index, letting the block edit the buffer.
    #
    # The block receives each selection moved through the edits of earlier
    # calls and kept inside the buffer. Each call must edit the buffer after
    # the edits of earlier calls, unless *may_append* is true: overlapping
    # selections may then edit anywhere after their own start. The list is
    # current afterwards.
    def edit_each(*, may_append : Bool = false, & : Selection, Int32 -> Selection) : Nil
      update
      if may_append && overlapping?
        timestamp = @timestamp
        scratch = Slice(Selection).new(1, @selections.unsafe_fetch(0))
        @selections.size.times do |index|
          scratch[0] = @selections.unsafe_fetch(index)
          @buffer.update_ranges(scratch, timestamp)
          @selections[index] = yield SelectionList.clamped(@buffer, scratch[0]), index
        end
        @timestamp = @buffer.timestamp
      else
        tracker = ForwardChangesTracker.new
        @selections.size.times do |index|
          sel = @selections.unsafe_fetch(index)
          moved = sel.moved(tracker.new_coord_tolerant(sel.anchor), tracker.new_coord_tolerant(sel.cursor))
          @selections[index] = yield SelectionList.clamped(@buffer, moved), index
          @timestamp = tracker.update(@buffer, @timestamp)
        end
      end
      clamp_selections
    end

    # Returns the text of each selection.
    def contents : Array(String)
      update
      @selections.map { |sel| @buffer.string(sel.to_range) }
    end

    # Returns the selections as `line.column,line.column` descriptions of
    # anchor and cursor, counted from 1 and separated by spaces, starting at
    # the main selection.
    #
    # Columns count by *column_type*; *tabstop* applies to
    # `ColumnType::DisplayColumn`.
    def describe(*, column_type : ColumnType = ColumnType::Byte, tabstop : ColumnCount | Int = 8) : String
      update
      String.build do |io|
        size.times do |offset|
          io << ' ' unless offset.zero?
          sel = @selections.unsafe_fetch((@main_index + offset) % size)
          describe(io, sel.anchor, column_type, tabstop)
          io << ','
          describe(io, sel.cursor, column_type, tabstop)
        end
      end
    end

    # Returns an independent copy of the list, for the same buffer.
    def dup : SelectionList
      SelectionList.new(@buffer, @selections.dup, @main_index, @timestamp)
    end

    def ==(other : SelectionList) : Bool
      @buffer.same?(other.buffer) && @main_index == other.main_index && @selections == other.@selections
    end

    # Returns `true` when *other* has the same selections in the same
    # buffer, whichever is main.
    protected def same_selections?(other : SelectionList) : Bool
      @buffer.same?(other.buffer) && @selections == other.@selections
    end

    # Takes the selections, main index and timestamp of *other*.
    protected def assign(other : SelectionList) : Nil
      @selections = other.@selections.dup
      @main_index = other.main_index
      @timestamp = other.timestamp
    end

    def hash(hasher)
      hasher = @main_index.hash(hasher)
      @selections.hash(hasher)
    end

    def to_s(io : IO) : Nil
      io << "SelectionList(main: " << @main_index << ", "
      @selections.join(io, ", ")
      io << ')'
    end

    def inspect(io : IO) : Nil
      to_s(io)
    end

    # Returns a copy of *selections* after checking it is non-empty and
    # *main_index* is in range.
    protected def self.copy(selections : Indexable(Selection), main_index : Int) : Array(Selection)
      raise ArgumentError.new("no selections") if selections.empty?
      raise IndexError.new("invalid main selection index") unless 0 <= main_index < selections.size
      Array(Selection).new(selections.size) { |i| selections[i] }
    end

    # Orders by `Selection#min`, then by `Selection#max`.
    protected def self.compare(a : Selection, b : Selection) : Int32
      a_min = a.min
      b_min = b.min
      a_min == b_min ? a.max <=> b.max : a_min <=> b_min
    end

    # Stable-sorts *selections* and returns the new index of the one at
    # *main_index*.
    protected def self.sort_selections(selections : Array(Selection), main_index : Int32) : Int32
      sorted = (1...selections.size).all? { |i| compare(selections.unsafe_fetch(i - 1), selections.unsafe_fetch(i)) <= 0 }
      return main_index if sorted
      main = selections[main_index]
      index = 0
      selections.each_with_index do |sel, i|
        order = compare(sel, main)
        index += 1 if order < 0 || (order == 0 && i < main_index)
      end
      selections.sort! { |a, b| compare(a, b) }
      index
    end

    # Merges neighbours of the sorted *selections* for which the block is
    # true and returns the new index of the main selection at *main_index*.
    protected def self.merge_selections(selections : Array(Selection), main_index : Int32, & : Selection, Selection -> Bool) : Int32
      return main_index if selections.size < 2
      kept = 0
      (1...selections.size).each do |index|
        current = selections.unsafe_fetch(kept)
        other = selections.unsafe_fetch(index)
        if yield current, other
          min = current.min <= other.min ? current.min : other.min
          max = current.max >= other.max ? current.max : other.max
          selections[kept] = current.with_min_max(min, max)
          main_index -= 1 if kept < main_index
        else
          kept += 1
          selections[kept] = other if kept != index
        end
      end
      selections.truncate(0, kept + 1)
      main_index
    end

    protected def self.clamped(buffer : Buffer, sel : Selection) : Selection
      sel.moved(buffer.clamp(sel.anchor), buffer.clamp(sel.cursor))
    end

    private def self.parse_selection(buffer : Buffer, description : String, column_type : ColumnType, tabstop : ColumnCount | Int) : Selection
      comma = description.byte_index(',')
      dot_anchor = description.byte_index('.')
      dot_cursor = comma && description.byte_index('.', comma + 1)
      unless comma && dot_anchor && dot_anchor < comma && dot_cursor
        raise ArgumentError.new("'#{description}' does not follow <line>.<column>,<line>.<column> format")
      end
      anchor = parse_coord(buffer, number(description, 0, dot_anchor) - 1, number(description, dot_anchor + 1, comma) - 1, column_type, tabstop)
      cursor = parse_coord(buffer, number(description, comma + 1, dot_cursor) - 1, number(description, dot_cursor + 1, description.bytesize) - 1, column_type, tabstop)
      Selection.new(anchor, cursor)
    end

    private def self.number(description : String, from : Int32, to : Int32) : Int32
      text = description.byte_slice(from, to - from)
      value = text.to_i?(whitespace: false) unless text.starts_with?('+')
      value || raise ArgumentError.new("#{text} is not a number")
    end

    private def self.parse_coord(buffer : Buffer, line : Int32, column : Int32, column_type : ColumnType, tabstop : ColumnCount | Int) : Coord
      raise missing_coord(line, column) if line < 0 || column < 0
      case column_type
      in .byte?
        Coord.new(line, column)
      in .codepoint?
        raise missing_coord(line, column) unless buffer.line_count > line
        bytes = buffer[line].to_slice
        start, stop = Utf8.iterators(bytes)
        raise missing_coord(line, column) unless Utf8.distance(start, stop) > column
        Coord.new(line, Utf8.advance(start, stop, CharCount.new(column)).index)
      in .display_column?
        unless buffer.line_count > line && buffer.column_length(line, tabstop) > column
          raise missing_coord(line, column)
        end
        Coord.new(line, buffer.byte_at_column(DisplayCoord.new(line, column), tabstop))
      end
    end

    private def self.missing_coord(line : Int32, column : Int32) : ArgumentError
      ArgumentError.new("coordinate #{line + 1}.#{column + 1} does not exist in buffer")
    end

    private def check(selections : Array(Selection)) : Nil
      selections.each do |sel|
        unless inside?(sel.anchor) && inside?(sel.cursor)
          raise ArgumentError.new("#{sel} is outside the buffer")
        end
      end
    end

    private def inside?(coord : Coord) : Bool
      @buffer.valid?(coord) && !@buffer.end?(coord)
    end

    private def overlapping? : Bool
      (1...size).any? { |i| @selections.unsafe_fetch(i - 1).overlaps?(@selections.unsafe_fetch(i)) }
    end

    private def sort_selections : Nil
      @main_index = SelectionList.sort_selections(@selections, @main_index)
    end

    private def merge_selections(& : Selection, Selection -> Bool) : Nil
      @main_index = SelectionList.merge_selections(@selections, @main_index) { |a, b| yield a, b }
    end

    private def merge_overlaps : Nil
      merge_selections { |a, b| a.overlaps?(b) }
    end

    private def clamp_selections : Nil
      @selections.map! { |sel| SelectionList.clamped(@buffer, sel) }
    end

    private def codepoints_before(coord : Coord) : Int32
      start, _ = Utf8.iterators(@buffer[coord.line].to_slice)
      Utf8.distance(start, start + coord.column.to_i).to_i
    end

    private def describe(io : IO, coord : Coord, column_type : ColumnType, tabstop : ColumnCount | Int) : Nil
      column = case column_type
               in .byte?           then coord.column.to_i
               in .codepoint?      then codepoints_before(coord)
               in .display_column? then @buffer.column(coord, tabstop).to_i
               end
      io << coord.line.to_i + 1 << '.' << column + 1
    end
  end

  class Buffer
    # Returns selections covering the text inserted since *timestamp* and the
    # positions where text was erased, sorted and merged where they touch.
    def modified_ranges(timestamp : Int) : Array(Selection)
      ranges = [] of Selection
      changes = changes_since(timestamp)
      start = 0
      while start < changes.size
        forward_end = forward_sorted_until(changes, start)
        backward_end = backward_sorted_until(changes, start)
        if forward_end >= backward_end
          update_forward(changes[start, forward_end - start], ranges)
          SelectionList.merge_selections(ranges, 0) { |a, b| a.overlaps?(b) }
          (start...forward_end).each { |index| ranges << modified_range(changes[index]) }
          start = forward_end
        else
          update_backward(changes[start, backward_end - start], ranges)
          SelectionList.merge_selections(ranges, 0) { |a, b| a.overlaps?(b) }
          tracker = ForwardChangesTracker.new
          (backward_end - 1).downto(start) do |index|
            original = changes[index]
            change = Change.new(original.type, tracker.new_coord(original.begin), tracker.new_coord(original.end))
            ranges << modified_range(change)
            tracker.update(change)
          end
          start = backward_end
        end
        ranges.sort! { |a, b| SelectionList.compare(a, b) }
        SelectionList.merge_selections(ranges, 0) { |a, b| a.overlaps?(b) }
      end

      last = end_coord
      ranges.map! { |range| Selection.new(range.anchor <= last ? range.anchor : last, range.cursor <= last ? range.cursor : last) }
      SelectionList.merge_selections(ranges, 0) { |a, b| a.max == last || char_next(a.max) >= b.min }
      ranges.map! do |range|
        anchor = end?(range.anchor) ? back_coord : range.anchor
        cursor = end?(range.cursor) ? back_coord : range.cursor
        cursor = char_prev(cursor) if anchor != cursor
        Selection.new(anchor, cursor)
      end
    end

    private def modified_range(change : Change) : Selection
      change.insert? ? Selection.new(change.begin, change.end) : Selection.new(change.begin)
    end
  end
end
