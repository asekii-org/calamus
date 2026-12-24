module Calamus
  # Where `SelectionList#begin_insert` puts the cursors before typing.
  enum InsertMode
    # Before each selection.
    Insert
    # After each selection.
    Append
    # In place of each selection, which is erased.
    Replace
    # At the first non-blank character of each selection's first line.
    InsertAtLineBegin
    # At the end of each selection's last line.
    AppendAtLineEnd
    # On new empty lines below each selection.
    OpenLineBelow
    # On new empty lines above each selection.
    OpenLineAbove
  end

  # Typing started by `SelectionList#begin_insert`.
  struct InsertSession
    getter selections : SelectionList
    getter mode : InsertMode

    # :nodoc:
    def initialize(@selections : SelectionList, @mode : InsertMode)
    end

    # Finishes typing.
    #
    # After `InsertMode::Append`, cursors past their anchor move back onto
    # the last typed character.
    def finish : Nil
      @selections.end_insert(@mode)
    end
  end

  # Where `SelectionList#paste` and `SelectionList#paste_all` put text.
  enum PasteMode
    # After each selection, or on the next line when every string is whole
    # lines.
    Append
    # Before each selection, or at the start of its line when every string
    # is whole lines.
    Insert
    # In place of each selection.
    Replace
  end

  class SelectionList
    # Inserts *strings* at the cursors, the first string at the first cursor
    # and the last string at any remaining cursors.
    #
    # Selections starting at or after a cursor move after the inserted text.
    def insert(strings : Indexable(String)) : Nil
      return if strings.empty?
      edit_each do |sel, index|
        range = @buffer.insert(sel.cursor, strings[Math.min(index, strings.size - 1)])
        anchor = @buffer.clamp(moved_by_insert(sel.anchor, range))
        sel.moved(anchor, @buffer.clamp(moved_by_insert(sel.cursor, range)))
      end
    end

    # :ditto:
    def insert(string : String) : Nil
      insert({string})
    end

    # Replaces the text of each selection with *strings*, the first string
    # for the first selection and the last string for any remaining ones.
    #
    # Each selection then covers its new text, or the character after it when
    # the new text is empty.
    def replace(strings : Indexable(String)) : Nil
      return if strings.empty?
      edit_each do |sel, index|
        replaced(sel, @buffer.replace(sel.to_range, strings[Math.min(index, strings.size - 1)]))
      end
    end

    # :ditto:
    def replace(string : String) : Nil
      replace({string})
    end

    # Erases the text of each selection, merging overlapping selections
    # first, and collapses each to where its text was.
    def erase : Nil
      update
      merge_overlaps
      tracker = ForwardChangesTracker.new
      @selections.map! do |sel|
        range = Selection.new(tracker.new_coord(sel.anchor), tracker.new_coord(sel.cursor)).to_range
        position = @buffer.erase(range)
        @timestamp = tracker.update(@buffer, @timestamp)
        sel.moved(position)
      end
      clamp_selections
    end

    # Erases the character before each cursor not at the buffer start, as
    # backspace does in insert mode.
    #
    # Selections that end up overlapping are kept apart.
    def erase_before_cursors : Nil
      update
      targets = @selections.compact_map do |sel|
        Selection.new(@buffer.char_prev(sel.cursor)) unless sel.cursor == Coord.new
      end
      SelectionList.new(@buffer, targets).erase unless targets.empty?
      update(merge: false)
    end

    # Erases the character at each cursor, as delete does in insert mode.
    def erase_at_cursors : Nil
      update
      SelectionList.new(@buffer, @selections.map { |sel| Selection.new(sel.cursor) }).erase
      update
    end

    # Moves each cursor by *offset* characters, collapsing its selection onto
    # it unless *extend* is true.
    #
    # Cursors cross line ends and stop at the buffer's start and its last
    # character. Overlapping selections are merged.
    def move_cursors(offset : CharCount, *, extend extending : Bool = false) : Nil
      map! do |sel|
        cursor = @buffer.offset_coord(sel.cursor, offset)
        sel.moved(extending ? sel.anchor : cursor, cursor)
      end
    end

    # Moves each cursor by *offset* lines, collapsing its selection onto it
    # unless *extend* is true.
    #
    # Cursors keep the display column they aim for, with tabs reaching the
    # next multiple of *tabstop*. They stay before the newline of a shorter
    # line unless *line_end* is true. Overlapping selections are merged.
    def move_cursors(offset : LineCount, *, tabstop : ColumnCount | Int = 8, extend extending : Bool = false, line_end : Bool = false) : Nil
      map! do |sel|
        cursor = @buffer.offset_coord(sel.cursor_and_target, offset, tabstop, line_end: line_end)
        sel.moved(extending ? sel.anchor : cursor.coord, cursor)
      end
    end

    # Places the cursors for typing in *mode*, editing the buffer when the
    # mode needs it.
    #
    # *count* is the number of lines `InsertMode::OpenLineBelow` and
    # `InsertMode::OpenLineAbove` open per selection, each getting a cursor.
    # Type with `#insert`, then call `InsertSession#finish` on the returned
    # session. Raises `ReadOnlyError` when the buffer is read-only.
    def begin_insert(mode : InsertMode, count : Int = 1) : InsertSession
      raise ReadOnlyError.new if @buffer.read_only?
      update
      case mode
      in .insert?
        @selections.map! { |sel| sel.moved(sel.max, sel.min) }
      in .replace?
        erase
      in .append?
        @selections.map! do |sel|
          appended = sel.moved(sel.min, @buffer.char_next(sel.max))
          @buffer.insert(@buffer.end_coord, "\n") if appended.cursor == @buffer.end_coord
          appended
        end
        update
      in .append_at_line_end?
        @selections.map! do |sel|
          line = sel.max.line
          sel.moved(Coord.new(line, @buffer.line_length(line) - 1))
        end
        sort_selections
      in .insert_at_line_begin?
        @selections.map! { |sel| sel.moved(line_begin(sel.min.line)) }
        sort_selections
      in .open_line_below?
        open_lines(count, below: true)
      in .open_line_above?
        open_lines(count, below: false)
      end
      InsertSession.new(self, mode)
    end

    protected def end_insert(mode : InsertMode) : Nil
      return unless mode.append?
      update
      @selections.map! do |sel|
        if sel.cursor > sel.anchor && sel.cursor > Coord.new
          sel.moved(sel.anchor, @buffer.char_prev(sel.cursor))
        else
          sel
        end
      end
    end

    # Pastes one of *strings* at each selection in *mode*, cycling through
    # them, and selects the pasted text.
    #
    # Strings that are all whole lines, ending in `'\n'`, paste on line
    # boundaries.
    def paste(strings : Indexable(String), mode : PasteMode = PasteMode::Append) : Nil
      return if strings.empty?
      linewise = linewise?(strings)
      last = Coord.new
      edit_each(may_append: mode.append?) do |sel, index|
        string = strings[index % strings.size]
        range = if mode.replace?
                  @buffer.replace(sel.to_range, string)
                else
                  @buffer.insert(paste_position(sel.min, sel.max > last ? sel.max : last, mode, linewise), string)
                end
        pasted = replaced(sel, range)
        last = pasted.max
        pasted
      end
    end

    # Pastes all of *strings*, joined, at each selection in *mode*, and
    # selects each pasted string; the last one becomes main.
    #
    # Empty strings are skipped. Raises `ArgumentError` when there is
    # nothing to paste.
    def paste_all(strings : Indexable(String), mode : PasteMode = PasteMode::Append) : Nil
      text = String::Builder.new
      offsets = [] of {Int32, Int32}
      strings.each do |string|
        next if string.empty?
        text << string
        it, end_it = Utf8.iterators(string.to_slice)
        offsets << {Utf8.previous(end_it, it).index, string.bytesize}
      end
      raise ArgumentError.new("nothing to paste") if offsets.empty?
      all = text.to_s
      linewise = linewise?(strings)
      result = Array(Selection).new(size * offsets.size)
      edit_each(may_append: mode.append?) do |sel|
        range = if mode.replace?
                  @buffer.replace(sel.to_range, all)
                else
                  @buffer.insert(paste_position(sel.min, sel.max, mode, linewise), all)
                end
        position = range.begin
        offsets.each do |cursor_offset, length|
          cursor = @buffer.advance(position, cursor_offset)
          result << Selection.new(position, cursor)
          position = @buffer.advance(cursor, length - cursor_offset)
        end
        sel
      end
      set(result)
    end

    private def moved_by_insert(coord : Coord, range : Range(Coord, Coord)) : Coord
      from = range.begin
      to = range.end
      return coord if coord < from
      column = coord.line == from.line ? coord.column + (to.column - from.column) : coord.column
      Coord.new(coord.line + (to.line - from.line), column)
    end

    private def replaced(sel : Selection, range : Range(Coord, Coord)) : Selection
      max = range.end > range.begin ? @buffer.char_prev(range.end) : range.begin
      sel.with_min_max(range.begin, max)
    end

    private def line_begin(line : LineCount) : Coord
      text = @buffer[line]
      index = 0
      while index < text.bytesize && (text.byte_at(index) == ' '.ord || text.byte_at(index) == '\t'.ord)
        index += 1
      end
      index < text.bytesize && text.byte_at(index) != '\n'.ord ? Coord.new(line, index) : Coord.new(line)
    end

    private def open_lines(count : Int, below : Bool) : Nil
      count = Math.max(count, 1)
      lines = "\n" * count
      opened = Array(Selection).new(size * count)
      inserted = 0
      @selections.each do |sel|
        line = (below ? sel.max.line + 1 : sel.min.line) + inserted
        @buffer.insert(Coord.new(line), lines)
        count.times { |i| opened << Selection.new(Coord.new(line + i)) }
        inserted += count
      end
      set(opened, @main_index * count + count - 1)
    end

    private def paste_position(min : Coord, max : Coord, mode : PasteMode, linewise : Bool) : Coord
      if mode.append?
        return max if @buffer.end?(max)
        linewise ? Coord.new(Math.min(@buffer.line_count.to_i, max.line.to_i + 1)) : @buffer.char_next(max)
      else
        linewise ? Coord.new(min.line) : min
      end
    end

    private def linewise?(strings : Indexable(String)) : Bool
      strings.all? { |string| !string.empty? && string.ends_with?('\n') }
    end
  end
end
