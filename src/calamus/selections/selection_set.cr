module Calamus
  # How `SelectionList#combine` merges two lists.
  enum CombineMode
    # Keeps the selections of both lists, merging overlapping ones.
    Append
    # Spans each pair of selections from the first start to the last end.
    Union
    # Keeps the part each pair of selections shares.
    Intersect
    # Keeps the selection of each pair whose cursor comes first.
    LeftmostCursor
    # Keeps the selection of each pair whose cursor comes last.
    RightmostCursor
    # Keeps the longer selection of each pair.
    Longest
    # Keeps the shorter selection of each pair.
    Shortest
  end

  class SelectionList
    private SEARCH_SYNTAX = "^$\\.*+?()[]{}|"

    # Adds *count* copies of each selection on the lines after it, or before
    # it when *backward*, at the same display columns.
    #
    # Lines too short for a copy are skipped. Multi-line selections are
    # copied a whole selection height apart.
    def copy_to_next_lines(count : Int = 1, *, backward : Bool = false, tabstop : ColumnCount | Int = 8) : Nil
      update
      direction = backward ? -1 : 1
      copies = Math.max(count, 1)
      line_count = @buffer.line_count.to_i
      result = [] of Selection
      main_index = 0
      @selections.each_with_index do |sel, index|
        main_index = result.size if index == @main_index
        result << sel
        height = (sel.anchor.line.to_i - sel.cursor.line.to_i).abs + 1
        anchor_column = @buffer.column(sel.anchor, tabstop)
        cursor_column = @buffer.column(sel.cursor, tabstop)
        step = 0
        added = 0
        while added < copies
          step += 1
          offset = direction * step * height
          anchor_line = sel.anchor.line.to_i + offset
          cursor_line = sel.cursor.line.to_i + offset
          break unless 0 <= anchor_line < line_count && 0 <= cursor_line < line_count
          anchor_byte = @buffer.byte_at_column(DisplayCoord.new(anchor_line, anchor_column), tabstop)
          cursor_byte = @buffer.byte_at_column(DisplayCoord.new(cursor_line, cursor_column), tabstop)
          next if anchor_byte == @buffer.line_length(anchor_line) || cursor_byte == @buffer.line_length(cursor_line)

          main_index = result.size if index == @main_index
          cursor = CoordAndTarget.new(Coord.new(cursor_line, cursor_byte), sel.cursor_and_target.target)
          result << Selection.new(Coord.new(anchor_line, anchor_byte), cursor)
          added += 1
        end
      end
      set(result, main_index)
      merge_overlaps
    end

    # Repeats each selection so it appears *count* times, without repeating
    # selections that are already duplicated.
    #
    # The last copy of the main selection becomes main.
    def duplicate(count : Int = 2) : Nil
      update
      copies = Math.max(count, 1)
      result = [] of Selection
      main_index = 0
      last = nil
      @selections.each_with_index do |sel, index|
        repeated = last && last.anchor == sel.anchor && last.cursor == sel.cursor
        (repeated ? 1 : copies).times { result << sel }
        last = sel
        main_index = result.size - 1 if index == @main_index
      end
      set(result, main_index)
    end

    # Splits each multi-line selection into one selection per *count* lines,
    # keeping its direction.
    #
    # The last selection becomes main.
    def split_lines(count : Int = 1) : Nil
      update
      step = Math.max(count, 1)
      last_line = @buffer.line_count.to_i - 1
      result = [] of Selection
      @selections.each do |sel|
        if sel.anchor.line == sel.cursor.line
          result << sel
          next
        end
        min, max = sel.min, sel.max
        line = min.line.to_i
        while line <= max.line.to_i
          stop_line = Math.min(line + step - 1, last_line)
          first = Math.max(min, Coord.new(line))
          last = Math.min(max, Coord.new(stop_line, @buffer.line_length(stop_line) - 1))
          result << Selectors.keep_direction(Selection.new(first, last), sel)
          line += step
        end
      end
      set(result)
    end

    # Replaces each selection with its first and last characters.
    #
    # The last selection becomes main.
    def select_boundaries : Nil
      update
      result = [] of Selection
      @selections.each do |sel|
        result << Selection.new(sel.min)
        result << Selection.new(sel.max) unless sel.min == sel.max
      end
      set(result)
    end

    # Shrinks each selection to exclude its leading and trailing blanks,
    # removing the selections that hold only blanks.
    #
    # Raises `NoSelectionsError`, leaving the list unchanged, when every
    # selection holds only blanks.
    def trim : Nil
      update
      removed = [] of Int32
      trimmed = @selections.map_with_index do |sel, index|
        first, last = sel.min, sel.max
        while first != last && blank_at?(first)
          first = @buffer.char_next(first)
        end
        while first != last && blank_at?(last)
          last = @buffer.char_prev(last)
        end
        removed << index if first == last && blank_at?(first)
        sel.with_min_max(first, last)
      end
      raise NoSelectionsError.new if removed.size == trimmed.size

      @selections = trimmed
      removed.reverse_each do |index|
        @selections.delete_at(index)
        @main_index -= 1 if index < @main_index || @main_index == @selections.size
      end
    end

    # Keeps only the selection at *index*, the main one by default.
    #
    # Raises `IndexError` when *index* is out of range.
    def keep_only(index : Int = @main_index) : Nil
      update
      raise IndexError.new("invalid selection index: #{index}") unless 0 <= index < size
      @selections = [@selections[index]]
      @main_index = 0
    end

    # Reduces each selection to its cursor.
    def collapse : Nil
      update
      @selections.map! { |sel| sel.moved(sel.cursor, sel.cursor_and_target) }
    end

    # Swaps the anchor and the cursor of each selection.
    def flip : Nil
      update
      @selections.map! { |sel| sel.moved(sel.cursor, sel.anchor) }
    end

    # Turns each selection so its cursor is at its end.
    def ensure_forward : Nil
      update
      @selections.map! { |sel| sel.moved(sel.min, sel.max) }
    end

    # Replaces the selections with one selection of the whole buffer.
    def select_all : Nil
      set([Selection.new(Coord.new, CoordAndTarget.new(@buffer.back_coord, MAX_COLUMN))])
    end

    # Returns a `Pattern` source matching the text of any selection
    # literally.
    #
    # With *word_boundaries*, a text that starts or ends a word must start or
    # end a word where it matches.
    #
    # ```
    # Pattern.new(list.search_pattern(word_boundaries: true), backward: true)
    # ```
    def search_pattern(*, word_boundaries : Bool = false) : String
      update
      alternatives = @selections.map do |sel|
        first = sel.min
        stop = @buffer.char_next(sel.max)
        String.build do |io|
          io << "\\b" if word_boundaries && @buffer.bow?(first)
          @buffer.string(first...stop).each_char do |char|
            io << '\\' if SEARCH_SYNTAX.includes?(char)
            io << char
          end
          io << "\\b" if word_boundaries && @buffer.eow?(stop)
        end
      end
      alternatives.uniq!.join('|')
    end

    # Combines the selections with those of *other* as *mode* says, pairing
    # them by index unless appending. The main selection of *other* becomes
    # main.
    #
    # Raises `ArgumentError`, leaving the list unchanged, when *other*
    # belongs to another buffer, or when the lists differ in size and *mode*
    # is not `CombineMode::Append`.
    def combine(other : SelectionList, mode : CombineMode) : Nil
      raise ArgumentError.new("cannot combine selections from different buffers") unless other.buffer.same?(@buffer)
      update
      other.update
      if mode.append?
        set(@selections + other.@selections, size + other.main_index)
        merge_overlaps
        return
      end

      unless size == other.size
        raise ArgumentError.new("the two selection lists don't have the same number of elements (#{size} vs #{other.size})")
      end
      result = @selections.map_with_index { |sel, index| combined(sel, other[index], mode) }
      set(result, other.main_index)
    end

    private def combined(sel : Selection, other : Selection, mode : CombineMode) : Selection
      case mode
      in .union?
        sel.moved(Math.min(sel.min, other.min), Math.max(sel.max, other.max))
      in .intersect?
        sel.moved(Math.max(sel.min, other.min), Math.min(sel.max, other.max))
      in .leftmost_cursor?
        sel.cursor > other.cursor ? other : sel
      in .rightmost_cursor?
        sel.cursor < other.cursor ? other : sel
      in .longest?
        char_length(sel) < char_length(other) ? other : sel
      in .shortest?
        char_length(sel) > char_length(other) ? other : sel
      in .append?
        sel
      end
    end

    private def char_length(sel : Selection) : CharCount
      @buffer.char_length(sel.min..sel.max)
    end

    private def blank_at?(coord : Coord) : Bool
      Unicode.blank?(Utf8.codepoint(@buffer.iterator_at(coord), @buffer.end))
    end
  end
end
