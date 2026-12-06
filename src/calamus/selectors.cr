module Calamus
  # Which part of a text object a `Selectors` method selects, seen from the
  # cursor.
  enum ObjectSide
    # The whole object.
    Both
    # From the cursor back to the object's start.
    Begin
    # From the cursor on to the object's end.
    End
  end

  # :nodoc:
  # Kakoune's object flags, which the selector bodies are written against.
  @[Flags]
  enum ObjectFlags
    ToBegin
    ToEnd
    Inner
  end

  # How `SelectionList#reselect` combines each selection with the block's
  # result.
  enum SelectMode
    # Replaces the selection with the result.
    Replace
    # Moves the cursor to the result's cursor. The anchor moves to the
    # result's anchor only when both point the same way and it widens the
    # selection.
    Extend
    # Adds the main selection's result as the new main selection.
    Append
  end

  class SelectionList
    # Replaces each selection with the block's result according to *mode*,
    # then sorts the list and merges overlapping selections.
    #
    # The block returns `nil` to drop a selection. In `SelectMode::Append`
    # it runs on the main selection only. Raises `NoSelectionsError` when
    # every selection is dropped and `ArgumentError`, leaving the list
    # unchanged, when a result lies outside the buffer.
    #
    # ```
    # list.reselect { |sel| Selectors.to_next_word(list.buffer, sel) }
    # list.reselect(:extend) { |sel| Selectors.to_char(list.buffer, sel, ')') }
    # ```
    def reselect(mode : SelectMode = SelectMode::Replace, & : Selection -> Selection?) : Nil
      update
      if mode.append?
        result = yield main
        return unless result
        added = [result.captures.empty? ? result.with_captures(main.captures) : result] of Selection
        check(added)
        @selections.concat(added)
        @main_index = @selections.size - 1
      else
        main_index = @main_index
        kept = Array(Selection).new(@selections.size)
        @selections.each_with_index do |sel, index|
          result = yield sel
          if result
            updated = mode.extend? ? merged(sel, result) : result
            kept << updated.with_captures(result.captures.empty? ? sel.captures : result.captures)
          elsif index <= main_index && main_index != 0
            main_index -= 1
          end
        end
        raise NoSelectionsError.new if kept.empty?
        check(kept)
        @selections = kept
        @main_index = main_index
      end
      sort_selections
      merge_overlaps
    end

    private def merged(sel : Selection, result : Selection) : Selection
      anchor = sel.anchor
      if sel.cursor >= anchor && result.cursor > result.anchor
        anchor = Math.min(anchor, result.anchor)
      end
      if sel.cursor <= anchor && result.cursor < result.anchor
        anchor = Math.max(anchor, result.anchor)
      end
      Selection.new(anchor, result.cursor_and_target)
    end
  end

  # Computes selections for motions and text objects from a selection's
  # cursor.
  #
  # Each method returns the new selection, or `nil` when there is nothing
  # to select. Pass the results to `SelectionList#reselect`:
  #
  # ```
  # list.reselect { |sel| Selectors.word(list.buffer, sel, inner: true) }
  # ```
  #
  # Text objects select the whole object around the cursor, or with *side*
  # only the part before or after it; *inner* leaves out the blanks or
  # delimiters around it.
  #
  # The `nested_*` methods split every selection of a list into the objects
  # inside it, for `SelectionList#set`.
  module Selectors
    extend self

    # The bracket pairs `#matching` jumps between, each opening character
    # followed by its closing one.
    DEFAULT_MATCHING_PAIRS = {'(', ')', '{', '}', '[', ']', '<', '>'}

    # Decoded at the buffer end, like Kakoune's invalid codepoint.
    private END_CHAR = -1.unsafe_chr

    # Fullwidth forms end sentences too.
    private SENTENCE_ENDS = {'.', ';', '!', '?', '。', '．', '；', '！', '？'}

    private enum ArgumentClass
      None
      Opening
      Closing
      Delimiter
    end

    # A codepoint iterator over a buffer, ported from Kakoune's
    # `utf8::iterator<BufferIterator>`.
    private struct CharIterator
      getter base : BufferIterator

      def initialize(@base : BufferIterator, @begin : BufferIterator, @end : BufferIterator)
      end

      def value : Char
        @base == @end ? END_CHAR : Utf8.codepoint(@base, @end)
      end

      def succ : CharIterator
        CharIterator.new(Utf8.next(@base, @end), @begin, @end)
      end

      def pred : CharIterator
        CharIterator.new(Utf8.previous(@base, @begin), @begin, @end)
      end

      def coord : Coord
        @base.coord
      end

      def ==(other : CharIterator) : Bool
        @base == other.base
      end

      def ==(other : BufferIterator) : Bool
        @base == other
      end
    end

    # Returns the selection from the cursor to the start of the next word,
    # including the blanks after the cursor's word.
    def to_next_word(buffer : Buffer, selection : Selection, *, word_type : WordType = WordType::Word,
                     extra_word_chars : Indexable(Char) = DEFAULT_EXTRA_WORD_CHARS) : Selection?
      first = word_start(buffer, selection, word_type, extra_word_chars)
      return unless first
      stop = buffer.end
      last = skip_run(first.succ, first.value, stop, word_type, extra_word_chars)
      last = skip_while(last, stop) { |c| Unicode.horizontal_blank?(c) }
      range(first, last.pred)
    end

    # Returns the selection from the cursor to the end of the next word,
    # including the blanks before it.
    def to_next_word_end(buffer : Buffer, selection : Selection, *, word_type : WordType = WordType::Word,
                         extra_word_chars : Indexable(Char) = DEFAULT_EXTRA_WORD_CHARS) : Selection?
      first = word_start(buffer, selection, word_type, extra_word_chars)
      return unless first
      stop = buffer.end
      last = skip_while(first, stop) { |c| Unicode.horizontal_blank?(c) }
      last = skip_run(last, last.value, stop, word_type, extra_word_chars)
      range(first, last.pred)
    end

    # Returns the selection from the cursor back to the start of the
    # previous word, including the blanks before the cursor.
    def to_previous_word(buffer : Buffer, selection : Selection, *, word_type : WordType = WordType::Word,
                         extra_word_chars : Indexable(Char) = DEFAULT_EXTRA_WORD_CHARS) : Selection?
      start = buffer.begin
      first = chars(buffer, selection.cursor)
      return if first == start
      if Unicode.categorize(first.value, extra_word_chars, word_type) !=
           Unicode.categorize(first.pred.value, extra_word_chars, word_type)
        first = first.pred
      end
      first, _ = skip_while_reverse(first, start) { |c| Unicode.eol?(c) }
      last, with_end = skip_while_reverse(first, start) { |c| Unicode.horizontal_blank?(c) }
      c = last.value
      if Unicode.word?(c, word_type, extra_word_chars)
        last, with_end = skip_while_reverse(last, start) { |ch| Unicode.word?(ch, word_type, extra_word_chars) }
      elsif Unicode.punctuation?(c, extra_word_chars)
        last, with_end = skip_while_reverse(last, start) { |ch| Unicode.punctuation?(ch, extra_word_chars) }
      end
      range(first, with_end ? last : last.succ)
    end

    # Returns the selection from the first bracket at or after the cursor
    # to its match, or from the first one at or before it when *backward*
    # is true.
    #
    # *pairs* lists each opening character followed by its closing one.
    # Raises `ArgumentError` when *pairs* has an odd size or a character
    # that is not punctuation.
    def matching(buffer : Buffer, selection : Selection, *, backward : Bool = false,
                 pairs : Indexable(Char) = DEFAULT_MATCHING_PAIRS) : Selection?
      check_pairs(pairs)
      start = buffer.begin
      stop = buffer.end
      it = chars(buffer, selection.cursor)
      index = nil
      if backward
        loop do
          index = pairs.index(it.value)
          break if index || it == start
          it = it.pred
        end
      else
        while it != stop
          index = pairs.index(it.value)
          break if index
          it = it.succ
        end
      end
      return unless index

      first = it
      level = 0
      if index.even?
        opening, closing = pairs[index], pairs[index + 1]
        while it != stop
          c = it.value
          if c == opening
            level += 1
          elsif c == closing
            level -= 1
            return range(first, it) if level == 0
          end
          it = it.succ
        end
      else
        opening, closing = pairs[index - 1], pairs[index]
        loop do
          c = it.value
          if c == closing
            level += 1
          elsif c == opening
            level -= 1
            return range(first, it) if level == 0
          end
          break if it == start
          it = it.pred
        end
      end
      nil
    end

    # Returns the selection from the cursor to the *count*th *char* after
    # it, or before it when *backward* is true.
    #
    # The selection ends just short of *char* unless *inclusive* is true.
    def to_char(buffer : Buffer, selection : Selection, char : Char, *, count : Int = 1,
                inclusive : Bool = true, backward : Bool = false) : Selection?
      first = chars(buffer, selection.cursor)
      last = first
      remaining = count
      if backward
        start = buffer.begin
        return if first == start
        loop do
          last, missing = skip_while_reverse(last.pred, start) { |c| c != char }
          return if missing
          remaining -= 1
          break unless remaining > 0
        end
        range(first, inclusive ? last : last.succ)
      else
        stop = buffer.end
        loop do
          last = skip_while(last.succ, stop) { |c| c != char }
          return if last == stop
          remaining -= 1
          break unless remaining > 0
        end
        range(first, inclusive ? last : last.pred)
      end
    end

    # Returns the selection from the cursor to the last character before
    # its line's end, or only that character when *collapse* is true.
    #
    # The cursor aims to stay before line ends in vertical moves.
    def to_line_end(buffer : Buffer, selection : Selection, *, collapse : Bool = false) : Selection
      cursor = selection.cursor
      line = cursor.line
      eol = Coord.new(line, buffer.line_length(line) - 1)
      last = eol.column.zero? ? eol : buffer.char_prev(eol)
      last = cursor if last < cursor
      Selection.new(collapse ? last : cursor, CoordAndTarget.new(last, MAX_NON_EOL_COLUMN))
    end

    # Returns the selection from the cursor to its line's start, or only
    # that character when *collapse* is true.
    def to_line_begin(buffer : Buffer, selection : Selection, *, collapse : Bool = false) : Selection
      first = Coord.new(selection.cursor.line)
      Selection.new(collapse ? first : selection.cursor, first)
    end

    # Returns the first non-blank character of the cursor's line, or its
    # line end when the line is blank.
    def to_first_non_blank(buffer : Buffer, selection : Selection) : Selection
      line = selection.cursor.line
      it = skip_while(chars(buffer, Coord.new(line)), buffer.iterator_at(Coord.new(line + 1))) do |c|
        Unicode.horizontal_blank?(c)
      end
      Selection.new(it.coord)
    end

    # Returns *selection* extended to the whole lines it touches, line ends
    # included.
    #
    # The cursor aims for the line end in vertical moves.
    def whole_lines(buffer : Buffer, selection : Selection) : Selection
      anchor = selection.anchor
      cursor = selection.cursor
      if anchor <= cursor
        anchor = Coord.new(anchor.line)
        cursor = Coord.new(cursor.line, buffer.line_length(cursor.line) - 1)
      else
        cursor = Coord.new(cursor.line)
        anchor = Coord.new(anchor.line, buffer.line_length(anchor.line) - 1)
      end
      Selection.new(anchor, CoordAndTarget.new(cursor, MAX_COLUMN))
    end

    # Returns *selection* reduced to the whole lines it contains, or `nil`
    # when it contains none.
    #
    # The cursor aims for the line end in vertical moves.
    def trim_partial_lines(buffer : Buffer, selection : Selection) : Selection?
      forward = selection.anchor <= selection.cursor
      first = selection.min
      last = selection.max
      first = Coord.new(first.line + 1) unless first.column.zero?
      if last.column != buffer.line_length(last.line) - 1
        return if last.line.zero?
        previous = last.line - 1
        last = Coord.new(previous, buffer.line_length(previous) - 1)
      end
      return if first > last
      if forward
        Selection.new(first, CoordAndTarget.new(last, MAX_COLUMN))
      else
        Selection.new(last, CoordAndTarget.new(first, MAX_COLUMN))
      end
    end

    # Returns the word under the cursor, or `nil` when the cursor is not
    # on a word character.
    #
    # Without *inner*, the selection includes the blanks after
    # the word.
    def word(buffer : Buffer, selection : Selection, *, inner : Bool = false, side : ObjectSide = ObjectSide::Both,
             word_type : WordType = WordType::Word,
             extra_word_chars : Indexable(Char) = DEFAULT_EXTRA_WORD_CHARS) : Selection?
      flags = object_flags(inner, side)
      first = chars(buffer, selection.cursor)
      return unless Unicode.word?(first.value, word_type, extra_word_chars)
      last = first
      if flags.to_begin?
        first, matched = skip_while_reverse(first, buffer.begin) { |c| Unicode.word?(c, word_type, extra_word_chars) }
        first = first.succ unless matched
      end
      if flags.to_end?
        stop = buffer.end
        last = skip_while(last, stop) { |c| Unicode.word?(c, word_type, extra_word_chars) }
        last = skip_while(last, stop) { |c| Unicode.horizontal_blank?(c) } unless flags.inner?
        last = last.pred
      end
      oriented(first, last, flags)
    end

    # Returns the number under the cursor, sign included, or `nil` when
    # the cursor is not on a digit, `'.'` or `'-'`.
    #
    # With *inner*, the number stops at a decimal point.
    def number(buffer : Buffer, selection : Selection, *, inner : Bool = false, side : ObjectSide = ObjectSide::Both) : Selection?
      flags = object_flags(inner, side)
      inner = flags.inner?
      first = chars(buffer, selection.cursor)
      last = first
      c = char_at(first)
      return unless number_char?(c, inner) || c == '-'
      if flags.to_begin?
        first, _ = skip_while_reverse(first, buffer.begin) { |ch| number_char?(ch, inner) }
        c = char_at(first)
        first = first.succ if !number_char?(c, inner) && c != '-' && first.succ != buffer.end
      end
      if flags.to_end?
        last = last.succ if char_at(last) == '-'
        last = skip_while(last, buffer.end) { |ch| number_char?(ch, inner) }
        last = last.pred if last != buffer.begin
      end
      oriented(first, last, flags)
    end

    # Returns the sentence around the cursor, or *count* sentences from
    # it.
    #
    # Sentences end at `.`, `;`, `!`, `?` or an empty line. Without
    # *inner*, the selection includes the blanks after the sentence.
    def sentence(buffer : Buffer, selection : Selection, *, inner : Bool = false, side : ObjectSide = ObjectSide::Both, count : Int = 1) : Selection?
      flags = object_flags(inner, side)
      start = buffer.begin
      stop = buffer.end
      first = chars(buffer, selection.cursor)
      last = first
      0.upto(repeats(count)) do |i|
        if !flags.to_end? && first != start
          previous, _ = skip_while_reverse(first.pred, start) { |c| Unicode.horizontal_blank?(c) || Unicode.eol?(c) }
          first = previous if sentence_end?(char_at(previous))
        end
        last = first if i == 0
        if flags.to_begin?
          saw_non_blank = false
          while first != start
            cur = char_at(first)
            prev = char_at(first.pred)
            saw_non_blank = true unless Unicode.horizontal_blank?(cur)
            if Unicode.eol?(prev) && Unicode.eol?(cur) && first.succ != stop
              first = first.succ
              break
            elsif sentence_end?(prev)
              break if saw_non_blank
              last = first.pred if flags.to_end?
            end
            first = first.pred
          end
          first = skip_while(first, stop) { |c| Unicode.horizontal_blank?(c) }
        end
        if flags.to_end?
          while last != stop
            cur = char_at(last)
            break if sentence_end?(cur) || (Unicode.eol?(cur) && (last.succ == stop || eol_at?(last.succ)))
            last = last.succ
          end
          if !flags.inner? && last != stop
            last = skip_while(last.succ, stop) { |c| Unicode.horizontal_blank?(c) }.pred
          end
        end
      end
      oriented(first, last, flags)
    end

    # Returns the paragraph around the cursor, or *count* paragraphs from
    # it.
    #
    # Paragraphs are separated by empty lines. Without
    # *inner*, the selection includes the empty lines after the paragraph.
    def paragraph(buffer : Buffer, selection : Selection, *, inner : Bool = false, side : ObjectSide = ObjectSide::Both, count : Int = 1) : Selection?
      flags = object_flags(inner, side)
      start = buffer.begin
      stop = buffer.end
      first = chars(buffer, selection.cursor)
      last = first
      0.upto(repeats(count)) do |i|
        if !flags.to_end? && first.coord > Coord.new(0, 1) && eol_at?(first.pred) &&
           first.pred != start && eol_at?(first.pred.pred)
          first = first.pred
        elsif flags.to_end? && first != start && first.succ != stop && eol_at?(first.pred) && eol_at?(first)
          first = first.succ
        end
        last = first if i == 0
        if flags.to_begin? && first != start
          first, _ = skip_while_reverse(first, start) { |c| Unicode.eol?(c) }
          last = first if flags.to_end?
          while first != start
            if eol_at?(first.pred) && eol_at?(first)
              first = first.succ
              break
            end
            first = first.pred
          end
        end
        if flags.to_end?
          last = last.succ if last != stop && eol_at?(last)
          while last != stop
            if last != start && eol_at?(last) && eol_at?(last.pred)
              last = skip_while(last, stop) { |c| Unicode.eol?(c) } unless flags.inner?
              break
            end
            last = last.succ
          end
          last = last.pred
        end
      end
      oriented(first, last, flags)
    end

    # Returns the run of spaces and tabs under the cursor, or `nil` when
    # the cursor is on neither.
    #
    # Without *inner*, line ends count as whitespace too.
    def whitespaces(buffer : Buffer, selection : Selection, *, inner : Bool = false, side : ObjectSide = ObjectSide::Both) : Selection?
      flags = object_flags(inner, side)
      inner = flags.inner?
      first = chars(buffer, selection.cursor)
      last = first
      return unless whitespace?(char_at(first), inner)
      if flags.to_begin?
        first, matched = skip_while_reverse(first, buffer.begin) { |c| whitespace?(c, inner) }
        first = first.succ unless matched
      end
      last = skip_while(last, buffer.end) { |c| whitespace?(c, inner) }.pred if flags.to_end?
      oriented(first, last, flags)
    end

    # Returns the lines around the cursor indented at least as deep as the
    # cursor's line, with tabs reaching the next multiple of *tabstop*.
    #
    # Empty lines belong to the block; an empty cursor line takes the
    # indent of the nearest non-empty line above, else below. With
    # *inner*, blank lines at the block's edges are left out.
    def indent(buffer : Buffer, selection : Selection, *, inner : Bool = false, side : ObjectSide = ObjectSide::Both,
               tabstop : ColumnCount | Int = 8) : Selection
      flags = object_flags(inner, side)
      tabstop = ColumnCount.new(tabstop).to_i
      pos = selection.cursor
      line = pos.line.to_i
      line_count = buffer.line_count.to_i
      indent = current_indent(buffer, line, tabstop)

      begin_line = line - 1
      if flags.to_begin?
        while begin_line >= 0 && (buffer[begin_line] == "\n" || indent_of(buffer[begin_line], tabstop) >= indent)
          begin_line -= 1
        end
      end
      begin_line += 1

      end_line = line + 1
      if flags.to_end?
        while end_line < line_count && (buffer[end_line] == "\n" || indent_of(buffer[end_line], tabstop) >= indent)
          end_line += 1
        end
      end
      end_line -= 1

      if flags.inner?
        while begin_line < end_line && only_whitespace?(buffer[begin_line])
          begin_line += 1
        end
        while begin_line < end_line && only_whitespace?(buffer[end_line])
          end_line -= 1
        end
      end

      first = flags.to_begin? ? Coord.new(begin_line) : pos
      last = flags.to_end? ? Coord.new(end_line, buffer.line_length(end_line) - 1) : pos
      flags.to_end? ? Selection.new(first, last) : Selection.new(last, first)
    end

    # Returns the argument under the cursor in a bracketed, comma or
    # semicolon separated list, *count* bracket levels up.
    #
    # Without *inner*, the selection includes one delimiter
    # and, for the first argument, the blanks after it.
    def argument(buffer : Buffer, selection : Selection, *, inner : Bool = false, side : ObjectSide = ObjectSide::Both, count : Int = 1) : Selection?
      flags = object_flags(inner, side)
      start = buffer.begin
      stop = buffer.end
      level = repeats(count)
      pos = chars(buffer, selection.cursor)
      kind = argument_class(char_at(pos))
      pos = pos.pred if (kind.opening? || kind.delimiter?) && pos != start

      first_arg = false
      first = pos
      depth = level
      while first != start
        kind = argument_class(char_at(first))
        if kind.closing?
          depth += 1
        elsif kind.opening?
          if depth == 0
            first_arg = true
            first = first.succ
            break
          end
          depth -= 1
        elsif kind.delimiter? && depth == 0
          first = first.succ
          break
        end
        first = first.pred
      end

      last_arg = false
      last = pos
      depth = level
      while last != stop
        kind = argument_class(char_at(last))
        if kind.opening?
          depth += 1
        elsif last != pos && kind.closing?
          if depth == 0
            last_arg = true
            last = last.pred
            break
          end
          depth -= 1
        elsif kind.delimiter? && depth == 0
          if first_arg && !flags.inner?
            while last.succ != stop && Unicode.blank?(char_at(last.succ))
              last = last.succ
            end
          end
          break
        end
        last = last.succ
      end

      if flags.inner?
        # Kakoune steps before the buffer start here; the port stays on it.
        last = last.pred unless last_arg || last == start
        first = skip_while(first, last) { |c| Unicode.blank?(c) }
        last, _ = skip_while_reverse(last, first) { |c| Unicode.blank?(c) }
      elsif !first_arg && last_arg && first != start
        first = first.pred
      end
      last = last.pred if last == stop

      if flags.to_begin? && !flags.to_end?
        Selection.new(pos.coord, first.coord)
      else
        Selection.new((flags.to_begin? ? first : pos).coord, last.coord)
      end
    end

    # Returns the words inside each selection of *list*.
    #
    # Without *inner*, each word includes the blanks after it.
    # Raises `NoSelectionsError` when the selections contain no word.
    def nested_words(list : SelectionList, *, inner : Bool = false, word_type : WordType = WordType::Word,
                     extra_word_chars : Indexable(Char) = DEFAULT_EXTRA_WORD_CHARS) : Array(Selection)
      flags = object_flags(inner)
      buffer = list.buffer
      nested(list) do |first, stop, result|
        it = first
        while it != stop
          it = skip_while(it, stop) { |c| !Unicode.word?(c, word_type, extra_word_chars) }
          break if it == stop
          word_start = it
          it = skip_while(it, stop) { |c| Unicode.word?(c, word_type, extra_word_chars) }
          it = skip_while(it, stop) { |c| Unicode.horizontal_blank?(c) } unless flags.inner?
          result << Selection.new(word_start.coord, buffer.char_prev(it.coord))
        end
      end
    end

    # Returns the numbers inside each selection of *list*, signs included.
    #
    # With *inner*, numbers stop at decimal points. Raises
    # `NoSelectionsError` when the selections contain no number.
    def nested_numbers(list : SelectionList, *, inner : Bool = false) : Array(Selection)
      flags = object_flags(inner)
      buffer = list.buffer
      inner = flags.inner?
      nested(list) do |it, stop, result|
        while it != stop
          it = skip_while(it, stop) { |c| !(c == '-' || number_char?(c, inner)) }
          break if it == stop
          number_start = it
          it = it.succ if char_at(it) == '-'
          it = skip_while(it, stop) { |c| number_char?(c, inner) }
          if it == number_start
            it = it.succ
          elsif digit_between?(number_start, it)
            result << Selection.new(number_start.coord, buffer.char_prev(it.coord))
          end
        end
      end
    end

    # Returns the sentences inside each selection of *list*.
    #
    # Without *inner*, each sentence includes the spaces after
    # it. Raises `NoSelectionsError` when the selections are blank.
    def nested_sentences(list : SelectionList, *, inner : Bool = false) : Array(Selection)
      flags = object_flags(inner)
      buffer = list.buffer
      nested(list) do |it, stop, result|
        while it != stop
          it = skip_while(it, stop) { |c| whitespace?(c, false) }
          break if it == stop
          sentence_start = it
          it = skip_while(it, stop) { |c| !sentence_end?(c) }
          if it != stop
            it = it.succ
            it = skip_while(it, stop) { |c| Unicode.horizontal_blank?(c) } unless flags.inner?
          end
          result << Selection.new(sentence_start.coord, buffer.char_prev(it.coord))
        end
      end
    end

    # Returns the paragraphs inside each selection of *list*.
    #
    # Without *inner*, each paragraph includes the empty lines
    # after it. Raises `NoSelectionsError` when the selections hold only
    # line ends.
    def nested_paragraphs(list : SelectionList, *, inner : Bool = false) : Array(Selection)
      flags = object_flags(inner)
      buffer = list.buffer
      nested(list) do |it, stop, result|
        while it != stop
          paragraph_start = skip_while(it, stop) { |c| Unicode.eol?(c) }
          # Kakoune selects past the selection here; the port stops.
          break if paragraph_start == stop
          eols = 0
          it = paragraph_start
          while it != stop
            if eol_at?(it)
              eols += 1
              break if eols == 2 && flags.inner?
            elsif eols >= 2
              break
            else
              eols = 0
            end
            it = it.succ
          end
          result << Selection.new(paragraph_start.coord, buffer.char_prev(it.coord))
        end
      end
    end

    # Returns the runs of spaces and tabs inside each selection of *list*.
    #
    # Without *inner*, line ends count as whitespace too.
    # Raises `NoSelectionsError` when the selections contain no whitespace.
    def nested_whitespaces(list : SelectionList, *, inner : Bool = false) : Array(Selection)
      flags = object_flags(inner)
      buffer = list.buffer
      inner = flags.inner?
      nested(list) do |it, stop, result|
        while it != stop
          it = skip_while(it, stop) { |c| !whitespace?(c, inner) }
          break if it == stop
          blank_start = it
          it = skip_while(it, stop) { |c| whitespace?(c, inner) }
          result << Selection.new(blank_start.coord, buffer.char_prev(it.coord))
        end
      end
    end

    # Returns the comma or semicolon separated arguments inside each
    # selection of *list*, skipping delimiters inside brackets.
    #
    # Without *inner*, each argument includes its delimiter.
    def nested_arguments(list : SelectionList, *, inner : Bool = false) : Array(Selection)
      flags = object_flags(inner)
      buffer = list.buffer
      inner = flags.inner?
      nested(list) do |it, stop, result|
        argument_start = it
        level = 0
        while it != stop
          kind = argument_class(char_at(it))
          if kind.opening?
            level += 1
          elsif kind.closing?
            level -= 1
          elsif kind.delimiter? && level == 0
            result << Selection.new(argument_start.coord, inner ? buffer.char_prev(it.coord) : it.coord)
            it = it.succ
            it = skip_while(it, stop) { |c| whitespace?(c, false) } if inner
            argument_start = it
            next
          end
          it = it.succ
        end
        result << Selection.new(argument_start.coord, buffer.char_prev(it.coord)) if argument_start != it
      end
    end

    # Returns the indented blocks among the lines of each selection of
    # *list*: each block starts at a non-blank line and holds the lines after
    # it indented deeper, with tabs reaching the next multiple of *tabstop*.
    #
    # Blocks cover whole lines. Blank lines inside a block belong to it;
    # without *inner*, the blank lines after a block belong to
    # it too. Raises `NoSelectionsError` when the selections cover only
    # blank lines.
    def nested_indents(list : SelectionList, *, inner : Bool = false,
                       tabstop : ColumnCount | Int = 8) : Array(Selection)
      flags = object_flags(inner)
      tabstop = ColumnCount.new(tabstop).to_i
      list.update
      buffer = list.buffer
      result = [] of Selection
      next_line = 0
      list.each do |sel|
        line = Math.max(next_line, sel.min.line.to_i)
        last_line = sel.max.line.to_i
        while line <= last_line
          if only_whitespace?(buffer[line])
            line += 1
            next
          end
          block_start = line
          indent = indent_of(buffer[line], tabstop)
          block_end = line
          line += 1
          while line <= last_line && (only_whitespace?(buffer[line]) || indent_of(buffer[line], tabstop) > indent)
            block_end = line unless only_whitespace?(buffer[line])
            line += 1
          end
          block_end = line - 1 unless flags.inner?
          result << Selection.new(Coord.new(block_start), Coord.new(block_end, buffer.line_length(block_end) - 1))
        end
        next_line = last_line + 1
      end
      raise NoSelectionsError.new("nothing selected") if result.empty?
      result
    end

    private def word_start(buffer : Buffer, selection : Selection, word_type : WordType,
                           extra_word_chars : Indexable(Char)) : CharIterator?
      stop = buffer.end
      first = chars(buffer, selection.cursor)
      return if first.succ == stop
      if Unicode.categorize(first.value, extra_word_chars, word_type) !=
           Unicode.categorize(first.succ.value, extra_word_chars, word_type)
        first = first.succ
      end
      first = skip_while(first, stop) { |c| Unicode.eol?(c) }
      first unless first == stop
    end

    # Skips the run of word or punctuation characters that *c* belongs to.
    private def skip_run(it : CharIterator, c : Char, stop : BufferIterator, word_type : WordType,
                         extra_word_chars : Indexable(Char)) : CharIterator
      if Unicode.word?(c, word_type, extra_word_chars)
        skip_while(it, stop) { |ch| Unicode.word?(ch, word_type, extra_word_chars) }
      elsif Unicode.punctuation?(c, extra_word_chars)
        skip_while(it, stop) { |ch| Unicode.punctuation?(ch, extra_word_chars) }
      else
        it
      end
    end

    private def nested(list : SelectionList, & : CharIterator, BufferIterator, Array(Selection) ->) : Array(Selection)
      list.update
      buffer = list.buffer
      result = [] of Selection
      list.each do |sel|
        yield chars(buffer, sel.min), buffer.iterator_at(buffer.char_next(sel.max)), result
      end
      raise NoSelectionsError.new("nothing selected") if result.empty?
      result
    end

    private def chars(buffer : Buffer, coord : Coord) : CharIterator
      CharIterator.new(buffer.iterator_at(coord), buffer.begin, buffer.end)
    end

    private def char_at(it : CharIterator) : Char
      it.value
    end

    private def eol_at?(it : CharIterator) : Bool
      it.base.value == 0x0A_u8
    end

    private def skip_while(it : I, limit, & : Char -> Bool) : I forall I
      while it != limit && yield(char_at(it))
        it = it.succ
      end
      it
    end

    # Returns the iterator and whether the block holds for its character.
    private def skip_while_reverse(it : I, limit, & : Char -> Bool) : {I, Bool} forall I
      while it != limit && yield(char_at(it))
        it = it.pred
      end
      {it, yield(char_at(it))}
    end

    private def range(first, last) : Selection
      Selection.new(first.coord, last.coord)
    end

    private def object_flags(inner : Bool, side : ObjectSide = ObjectSide::Both) : ObjectFlags
      flags = case side
              in .both?  then ObjectFlags[ToBegin, ToEnd]
              in .begin? then ObjectFlags::ToBegin
              in .end?   then ObjectFlags::ToEnd
              end
      inner ? flags | ObjectFlags::Inner : flags
    end

    private def oriented(first, last, flags : ObjectFlags) : Selection
      flags.to_end? ? Selection.new(first.coord, last.coord) : Selection.new(last.coord, first.coord)
    end

    private def repeats(count : Int) : Int32
      Math.max(count.to_i32, 1) - 1
    end

    private def check_pairs(pairs : Indexable(Char)) : Nil
      raise ArgumentError.new("matching pairs must come in pairs") if pairs.size.odd?
      pairs.each do |c|
        raise ArgumentError.new("matching pairs can only be punctuation") unless Unicode.punctuation?(c)
      end
    end

    private def number_char?(c : Char, inner : Bool) : Bool
      c.number? || (!inner && c == '.')
    end

    private def digit_between?(first : CharIterator, last : CharIterator) : Bool
      while first != last
        return true if char_at(first).number?
        first = first.succ
      end
      false
    end

    private def sentence_end?(c : Char) : Bool
      SENTENCE_ENDS.includes?(c)
    end

    private def whitespace?(c : Char, inner : Bool) : Bool
      Unicode.horizontal_blank?(c) || (!inner && Unicode.eol?(c))
    end

    private def argument_class(c : Char) : ArgumentClass
      case c
      when '(', '[', '{'      then ArgumentClass::Opening
      when ')', ']', '}'      then ArgumentClass::Closing
      when ',', ';', '，', '；' then ArgumentClass::Delimiter
      else                         ArgumentClass::None
      end
    end

    private def current_indent(buffer : Buffer, line : Int32, tabstop : Int32) : Int32
      line.downto(0) do |l|
        return indent_of(buffer[l], tabstop) unless buffer[l] == "\n"
      end
      (line + 1).upto(buffer.line_count.to_i - 1) do |l|
        return indent_of(buffer[l], tabstop) unless buffer[l] == "\n"
      end
      0
    end

    private def indent_of(line : String, tabstop : Int32) : Int32
      indent = 0
      line.each_byte do |byte|
        case byte
        when 0x20 then indent += 1
        when 0x09 then indent = (indent // tabstop + 1) * tabstop
        else           break
        end
      end
      indent
    end

    private def only_whitespace?(line : String) : Bool
      line.each_char.all? { |c| Unicode.blank?(c) }
    end
  end
end
