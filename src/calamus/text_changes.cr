module Calamus
  class SelectionList
    # Replaces every character of each selection with *char*.
    #
    # Overlapping selections are merged first; each selection then covers
    # its new text.
    def replace_chars(char : Char) : Nil
      merge_overlapping
      edit_each(may_append: true) do |sel|
        text = char.to_s * @buffer.char_length(sel.to_range).to_i
        replaced(sel, @buffer.replace(sel.to_range, text))
      end
    end

    # Converts the text of each selection to lowercase.
    def downcase : Nil
      map_chars { |c| Unicode.to_lower(c) }
    end

    # Converts the text of each selection to uppercase.
    def upcase : Nil
      map_chars { |c| Unicode.to_upper(c) }
    end

    # Swaps the case of every character in each selection.
    def swap_case : Nil
      map_chars do |c|
        lower = Unicode.to_lower(c)
        lower == c ? Unicode.to_upper(c) : lower
      end
    end

    # Joins the lines of each selection, or a single-line selection with the
    # next line, replacing each line end and the blanks after it with one
    # space.
    #
    # The selections keep covering their text, unless *select_spaces* is
    # true: the inserted spaces are then selected instead. Raises
    # `ReadOnlyError` when the buffer is read-only.
    def join_lines(*, select_spaces : Bool = false) : Nil
      raise ReadOnlyError.new if @buffer.read_only?
      update
      saved = dup
      spaces = [] of Selection
      last_line = @buffer.line_count - 1
      @selections.each do |sel|
        min_line = sel.min.line
        max_line = sel.max.line
        end_line = Math.min(last_line, min_line == max_line ? max_line + 1 : max_line)
        line = min_line
        while line < end_line
          eol = Coord.new(line, @buffer.line_length(line) - 1)
          it = @buffer.iterator_at(eol).succ
          stop = @buffer.end
          while it != stop && Unicode.horizontal_blank?(Utf8.codepoint(it, stop))
            it = Utf8.next(it, stop)
          end
          spaces << Selection.new(eol, @buffer.char_prev(it.coord))
          line += 1
        end
      end
      return if spaces.empty?
      set(spaces)
      merge_consecutive
      replace(" ")
      restore(saved) unless select_spaces
    end

    # Indents the lines of each selection by *count* levels of *width*
    # spaces, or of one tab each when *width* is zero.
    #
    # Empty lines stay unindented unless *empty_lines* is true. Each line is
    # indented once, even when several selections cover it.
    def indent(count : Int = 1, *, width : ColumnCount | Int = 4, empty_lines : Bool = false) : Nil
      count = Math.max(count, 1)
      width = ColumnCount.new(width).to_i
      text = width.zero? ? "\t" * count : " " * (width * count)
      each_line do |line|
        @buffer.insert(Coord.new(line), text) if empty_lines || @buffer.line_length(line) > 1
      end
    end

    # Removes *count* levels of indentation from the lines of each
    # selection, a level being *width* columns, or *tabstop* columns when
    # *width* is zero.
    #
    # Tabs advance to the next multiple of *tabstop*. A line indented by less
    # than the levels loses its indentation, unless *partial* is false: it
    # then stays as it is.
    def deindent(count : Int = 1, *, width : ColumnCount | Int = 4, tabstop : ColumnCount | Int = 8,
                 partial : Bool = true) : Nil
      tabstop = ColumnCount.new(tabstop).to_i
      width = ColumnCount.new(width).to_i
      level = (width.zero? ? tabstop : width) * Math.max(count, 1)
      each_line do |line|
        text = @buffer[line]
        indent = 0
        text.each_byte.with_index do |byte, column|
          case byte
          when '\t'.ord then indent = (indent // tabstop + 1) * tabstop
          when ' '.ord  then indent += 1
          else
            @buffer.erase(Coord.new(line)...Coord.new(line, column)) if partial && indent != 0
            break
          end
          if indent >= level
            @buffer.erase(Coord.new(line)...Coord.new(line, column + 1))
            break
          end
        end
      end
    end

    # Makes the selection *count* places after the main one the new main
    # selection, wrapping around, or *count* places before it when
    # *backward* is true.
    def rotate_main(count : Int = 1, *, backward : Bool = false) : Nil
      count = Math.max(count, 1).to_i32
      @main_index = backward ? (@main_index + size - count % size) % size : (@main_index + count) % size
    end

    # Rotates the texts of the selections by one place, within consecutive
    # groups of *group* selections, or of all of them when *group* is zero.
    #
    # Texts move to the next selection, the last text of a group to its
    # first, or the other way when *backward* is true. The main selection
    # follows its text. Each selection then covers its new text.
    def rotate_contents(group : Int = 0, *, backward : Bool = false) : Nil
      strings = contents
      group = size if group <= 0 || group > size
      count = 1 % group
      main = @main_index
      start = 0
      while start < size
        stop = Math.min(start + group, size)
        new_begin = backward ? start + count : stop - count
        strings[start...stop] = strings[start...stop].rotate(new_begin - start)
        if start <= main < stop
          main = main < new_begin ? stop - (new_begin - main) : start + (main - new_begin)
        end
        start = stop
      end
      replace(strings)
      @main_index = main
    end

    # Aligns the cursors of selections sharing lines into columns by
    # inserting padding before each selection.
    #
    # The first selection of each line forms the first column, the second
    # the next, and so on. Columns count tabs up to the next multiple of
    # *tabstop*. The padding is spaces, or tabs then spaces when *tabs* is
    # true. Raises `ArgumentError`, leaving the buffer unchanged, when a
    # selection spans several lines.
    def align(*, tabstop : ColumnCount | Int = 8, tabs : Bool = false) : Nil
      tabstop = ColumnCount.new(tabstop).to_i
      update
      columns = [] of Array(Int32)
      column = 0
      last_line = LineCount.new(-1)
      @selections.each_with_index do |sel, index|
        line = sel.cursor.line
        raise ArgumentError.new("align cannot work with multi line selections") if sel.anchor.line != line
        column = line == last_line ? column + 1 : 0
        columns << [] of Int32 if column == columns.size
        columns[column] << index
        last_line = line
      end
      columns.each do |indices|
        max_column = indices.max_of { |index| @buffer.column(@selections[index].cursor, tabstop).to_i }
        indices.each do |index|
          sel = @selections[index]
          position = sel.min
          count = max_column - @buffer.column(sel.cursor, tabstop).to_i
          next if count.zero?
          @buffer.insert(position, tabs ? tabbed_padding(position, count, tabstop) : " " * count)
        end
        update(merge: false)
      end
      update
    end

    # Replaces the leading blanks of every line covered by the selections
    # with those of the first line of the selection at *source*, the main
    # selection by default.
    #
    # Raises `IndexError`, leaving the buffer unchanged, when *source* is out
    # of range.
    def copy_indent(source : Int = main_index) : Nil
      raise IndexError.new("invalid selection index") unless 0 <= source < size
      update
      reference = @selections[source].min.line
      indent = @buffer[reference].byte_slice(0, leading_blanks(@buffer[reference]))
      lines = @selections.flat_map { |sel| (sel.min.line.to_i..sel.max.line.to_i).to_a }.uniq!
      lines.each do |line|
        next if line == reference
        @buffer.replace(Coord.new(line)...Coord.new(line, leading_blanks(@buffer[line])), indent)
      end
      update
    end

    # Replaces each tab inside the selections with the spaces reaching the
    # next multiple of *width* columns.
    #
    # Columns count tabs up to the next multiple of *tabstop*.
    def tabs_to_spaces(*, tabstop : ColumnCount | Int = 8, width : ColumnCount | Int = tabstop) : Nil
      update
      tabstop = ColumnCount.new(tabstop).to_i
      width = ColumnCount.new(width).to_i
      width = tabstop unless width.positive?
      targets = [] of Selection
      spaces = [] of String
      @selections.each do |sel|
        it = @buffer.iterator_at(sel.min)
        stop = @buffer.iterator_at(sel.max).succ
        while it != stop
          if it.value == '\t'.ord
            column = @buffer.column(it.coord, tabstop).to_i
            targets << Selection.new(it.coord)
            spaces << " " * ((column // width + 1) * width - column)
          end
          it = it.succ
        end
      end
      return if targets.empty?
      SelectionList.new(@buffer, targets).replace(spaces)
      update
    end

    # Replaces each run of spaces inside the selections that reaches a
    # multiple of *width* columns, or that a tab follows, with a tab.
    #
    # Columns count tabs up to the next multiple of *tabstop*.
    def spaces_to_tabs(*, tabstop : ColumnCount | Int = 8, width : ColumnCount | Int = tabstop) : Nil
      update
      tabstop = ColumnCount.new(tabstop).to_i
      width = ColumnCount.new(width).to_i
      width = tabstop unless width.positive?
      targets = [] of Selection
      @selections.each do |sel|
        it = @buffer.iterator_at(sel.min)
        stop = @buffer.iterator_at(sel.max).succ
        while it != stop
          unless it.value == ' '.ord
            it = it.succ
            next
          end
          run_end = it.succ
          column = @buffer.column(run_end.coord, tabstop).to_i
          while run_end != stop && run_end.value == ' '.ord && column % width != 0
            run_end = run_end.succ
            column += 1
          end
          if column % width == 0
            targets << Selection.new(it.coord, run_end.pred.coord)
          elsif run_end != stop && run_end.value == '\t'.ord
            targets << Selection.new(it.coord, run_end.coord)
          end
          it = run_end
        end
      end
      return if targets.empty?
      SelectionList.new(@buffer, targets).replace("\t")
      update
    end

    # Inserts *count* empty lines below each selection, or above it when
    # *above* is true, leaving the selections on their text.
    def add_empty_lines(count : Int = 1, *, above : Bool = false) : Nil
      count = Math.max(count, 1)
      update
      text = "\n" * count
      @selections.each_with_index do |sel, index|
        line = (above ? sel.min.line : sel.max.line + 1) + index * count
        @buffer.insert(Coord.new(line), text)
      end
      update
    end

    private def map_chars(& : Char -> Char) : Nil
      edit_each do |sel|
        it = @buffer.iterator_at(sel.min)
        stop = @buffer.iterator_at(@buffer.char_next(sel.max))
        text = String.build do |io|
          while it != stop
            cp, it = Utf8.read(it, stop)
            Utf8.encode(yield(cp), io)
          end
        end
        replaced(sel, @buffer.replace(sel.to_range, text))
      end
    end

    # Yields each line covered by the selections once, in order, then moves
    # the selections through the edits. Edits must keep the line count.
    private def each_line(& : LineCount ->) : Nil
      update
      next_line = LineCount.zero
      @selections.each do |sel|
        line = Math.max(next_line, sel.min.line)
        while line <= sel.max.line
          yield line
          line += 1
        end
        next_line = sel.max.line + 1
      end
      update
    end

    private def restore(saved : SelectionList) : Nil
      saved.update
      @selections = saved.@selections
      @main_index = saved.@main_index
      @timestamp = saved.@timestamp
    end

    private def tabbed_padding(position : Coord, count : Int32, tabstop : Int32) : String
      column = @buffer.column(position, tabstop).to_i
      target = column + count
      tab_column = column - column % tabstop
      tabs = (target - tab_column) // tabstop
      spaces = target - (tabs.zero? ? column : tab_column + tabs * tabstop)
      "\t" * tabs + " " * spaces
    end

    # Returns the byte size of the horizontal blanks *text* starts with.
    private def leading_blanks(text : String) : Int32
      reader = Char::Reader.new(text)
      while reader.has_next? && Unicode.horizontal_blank?(reader.current_char)
        reader.next_char
      end
      reader.pos
    end
  end
end
