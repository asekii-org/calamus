module Calamus
  class SelectionList
    # Selects the next match of *pattern* after each selection, or the
    # previous one when *backward*, *count* times, wrapping around the
    # buffer.
    #
    # With *extend*, each selection grows to its match instead and keeps its
    # groups, and the selections whose search wraps are dropped. Raises
    # `NoSelectionsError` when *pattern* matches nowhere, or when every
    # selection wraps; the list then stays as it was.
    def search(pattern : Pattern, *, extend extending : Bool = false, backward : Bool = false, count : Int = 1) : Nil
      update
      selections = @selections
      main_index = @main_index
      Math.max(count, 1).times do
        if extending
          kept = Array(Selection).new(selections.size)
          selections.each do |sel|
            found, wrapped = next_match(sel, pattern, backward)
            if !wrapped
              kept << merged(sel, found).with_captures(sel.captures)
            elsif kept.size <= main_index && main_index != 0
              main_index -= 1
            end
          end
          raise NoSelectionsError.new("All selections wrapped") if kept.empty?
          main_index = SelectionList.sort_selections(kept, main_index)
          selections = kept
        else
          selections = selections.map { |sel| Selectors.keep_direction(next_match(sel, pattern, backward)[0], sel) }
          main_index = SelectionList.sort_selections(selections, main_index)
          main_index = SelectionList.merge_selections(selections, main_index) { |a, b| a.overlaps?(b) }
        end
      end
      @selections = selections
      @main_index = main_index
    end

    # Selects the next match of *pattern* after the main selection, or the
    # previous one when *backward*, *count* times, and returns whether a
    # search wrapped around the buffer.
    #
    # With *append*, each match becomes a new main selection and the old
    # main one stays. Raises `NoSelectionsError` when *pattern* matches
    # nowhere; the list then stays as it was.
    def search_next(pattern : Pattern, *, append : Bool = false, backward : Bool = false, count : Int = 1) : Bool
      update
      selections = @selections.dup
      main_index = @main_index
      main_wrapped = false
      Math.max(count, 1).times do
        main = selections[main_index]
        found, wrapped = next_match(main, pattern, backward)
        found = Selectors.keep_direction(found, main)
        if append
          selections << found
          main_index = selections.size - 1
        else
          selections[main_index] = found
        end
        main_index = SelectionList.sort_selections(selections, main_index)
        main_index = SelectionList.merge_selections(selections, main_index) { |a, b| a.overlaps?(b) }
        main_wrapped ||= wrapped
      end
      @selections = selections
      @main_index = main_index
      main_wrapped
    end

    # Keeps the selections that hold a match of *pattern*, or with *invert*
    # those that do not.
    #
    # The last kept selection becomes the main one. Raises
    # `NoSelectionsError` when no selection is kept.
    def keep_matching(pattern : Pattern, *, invert : Bool = false) : Nil
      update
      vm = RegexEngine::VM(BufferIterator).new(pattern.program, RegexEngine::Mode[Search, AnyMatch, NoSaves])
      buffer_end = @buffer.end
      kept = @selections.select do |sel|
        first = @buffer.iterator_at(sel.min)
        last = Utf8.next(@buffer.iterator_at(sel.max), buffer_end)
        # Like Kakoune, the end of a selection never counts as an end of line.
        flags = Selectors.match_flags(@buffer, first, last) | RegexEngine::ExecFlags::NotEndOfLine
        vm.exec(first, last, first, last, flags) != invert
      end
      raise NoSelectionsError.new if kept.empty?
      @selections = kept
      @main_index = kept.size - 1
    end

    private def next_match(sel : Selection, pattern : Pattern, backward : Bool) : {Selection, Bool}
      Selectors.find_next_match(@buffer, sel, pattern, backward) ||
        raise NoSelectionsError.new("no matches found: '#{pattern.source}'")
    end
  end

  module Selectors
    # Returns the next match of *pattern* after *selection*, or the previous
    # one before it when *backward*, wrapping around the buffer, or `nil`
    # when *pattern* matches nowhere.
    #
    # The result runs in the search direction and holds the texts of the
    # groups.
    def next_match(buffer : Buffer, selection : Selection, pattern : Pattern, *, backward : Bool = false) : Selection?
      find_next_match(buffer, selection, pattern, backward).try &.[0]
    end

    # Returns the object around the cursor of *selection* that runs from a
    # match of *opening* to a match of *closing*, or `nil`.
    #
    # A `Char` stands for itself. Unless
    # *opening* and *closing* are the same, objects nest. *count* selects
    # the object that many levels out. Without *inner*, the
    # delimiters are part of the object, and a selection that already spans
    # it selects the next object out.
    #
    # ```
    # list.reselect { |sel| Selectors.surrounding(list.buffer, sel, '(', ')') }
    # ```
    def surrounding(buffer : Buffer, selection : Selection, opening : Pattern | Char, closing : Pattern | Char = opening,
                    *, inner : Bool = false, side : ObjectSide = ObjectSide::Both, count : Int = 1) : Selection?
      flags = object_flags(inner, side)
      opening = delimiter(opening)
      closing = delimiter(closing)
      level = repeats(count)
      pos = buffer.iterator_at(selection.cursor)
      found = find_surrounding(buffer, pos, opening, closing, flags, level)
      # When the ends to move stay where they are, select the parent object.
      if found && !flags.inner? &&
         (found[0].coord == selection.min || !flags.to_begin?) &&
         (found[1].coord == selection.max || !flags.to_end?)
        found = find_surrounding(buffer, pos, opening, closing, flags, level + 1)
      end
      return unless found
      first, last = found
      flags.to_end? ? Selection.new(first.coord, last.coord) : Selection.new(last.coord, first.coord)
    end

    # Returns, for each selection of *list*, the objects inside it that run
    # from a match of *opening* to a match of *closing*.
    #
    # A `Char` stands for itself. Unless *opening* and *closing* are the
    # same, objects nest, and *count* selects those that many levels deep.
    # An object left open at the end of a selection ends there. Raises
    # `NoSelectionsError` when there are none.
    def nested_surroundings(list : SelectionList, opening : Pattern | Char, closing : Pattern | Char = opening,
                            *, inner : Bool = false, count : Int = 1) : Array(Selection)
      flags = object_flags(inner)
      opening = delimiter(opening)
      closing = delimiter(closing)
      inner = flags.inner?
      buffer = list.buffer
      if opening.source == closing.source
        vm = search_vm(opening)
        nested(list) do |first, last, result|
          start : BufferIterator? = nil
          matches = RegexEngine::MatchIterator.new(vm, first.base, last, buffer.begin, buffer.end)
          while match = matches.next_match
            if open = start
              stop = buffer.char_prev((inner ? match.first : match.last).coord)
              result << Selection.new(open.coord, stop) if open.coord <= stop
              start = nil
            else
              start = inner ? match.last : match.first
            end
          end
          start.try { |open| result << Selection.new(open.coord, buffer.char_prev(last.coord)) }
        end
      else
        opening_vm = search_vm(opening)
        closing_vm = search_vm(closing)
        nested(list) do |first, last, result|
          openings = RegexEngine::MatchIterator.new(opening_vm, first.base, last, buffer.begin, buffer.end)
          closings = RegexEngine::MatchIterator.new(closing_vm, first.base, last, buffer.begin, buffer.end)
          start : BufferIterator? = nil
          level = -repeats(count) - 1
          open_match = openings.next_match
          close_match = closings.next_match
          while open_match && close_match
            advanced = false
            while open_match && (close_match.nil? || open_match.first < close_match.first)
              level += 1
              start = inner ? open_match.last : open_match.first if level == 0
              open_match = openings.next_match
              advanced = true
            end
            while close_match && (open_match.nil? || close_match.first < open_match.first)
              if level == 0 && (open = start)
                stop = buffer.char_prev((inner ? close_match.first : close_match.last).coord)
                result << Selection.new(open.coord, stop) if open.coord <= stop
                start = nil
              end
              level -= 1
              close_match = closings.next_match
              advanced = true
            end
            # Kakoune loops forever when both patterns match at the same place.
            break unless advanced
          end
          start.try { |open| result << Selection.new(open.coord, buffer.char_prev(last.coord)) }
        end
      end
    end

    # Returns the matches of *pattern* inside each selection of *list*, or
    # the parts its group *group* matched, holding the texts of all groups.
    #
    # The results are sorted and keep the direction of their selection.
    # Raises `ArgumentError` when *pattern* has no group *group*, and
    # `NoSelectionsError` when nothing matches.
    def matches(list : SelectionList, pattern : Pattern, *, group : Int = 0) : Array(Selection)
      check_group(pattern, group)
      list.update
      buffer = list.buffer
      vm = search_vm(pattern)
      result = [] of Selection
      list.each do |sel|
        first = buffer.iterator_at(sel.min)
        last = Utf8.next(buffer.iterator_at(sel.max), buffer.end)
        matches = RegexEngine::MatchIterator.new(vm, first, last, first, last, match_flags(buffer, first, last))
        while match = matches.next_match
          from = match.saves[group * 2]
          to = match.saves[group * 2 + 1]
          next if from.nil? || to.nil? || from == last
          to = Utf8.previous(to, from) unless from == to
          found = Selection.new(from.coord, to.coord, captures: capture_texts(buffer, match.saves))
          result << keep_direction(found, sel)
        end
      end
      raise NoSelectionsError.new("nothing selected") if result.empty?
      result.sort! { |a, b| SelectionList.compare(a, b) }
    end

    # Returns the parts of each selection of *list* between the matches of
    # *pattern*, or of its group *group*.
    #
    # The results keep the direction of their selection. Raises
    # `ArgumentError` when *pattern* has no group *group*, and
    # `NoSelectionsError` when nothing is left.
    def split(list : SelectionList, pattern : Pattern, *, group : Int = 0) : Array(Selection)
      check_group(pattern, group)
      list.update
      buffer = list.buffer
      buffer_end = buffer.end
      vm = search_vm(pattern)
      result = [] of Selection
      list.each do |sel|
        sel_first = buffer.iterator_at(sel.min)
        sel_last = Utf8.next(buffer.iterator_at(sel.max), buffer_end)
        first = sel_first
        matches = RegexEngine::MatchIterator.new(vm, sel_first, sel_last, sel_first, sel_last,
          match_flags(buffer, sel_first, sel_last))
        while match = matches.next_match
          from = match.saves[group * 2]
          to = match.saves[group * 2 + 1]
          # Kakoune reads unset positions here; a group that did not take
          # part splits nothing.
          next if from.nil? || to.nil? || from == buffer_end
          if from != sel_first
            stop = first == from ? from : Utf8.previous(from, first)
            result << keep_direction(Selection.new(first.coord, stop.coord), sel)
          end
          first = to
        end
        result << keep_direction(Selection.new(first.coord, sel.max), sel) if first.coord <= sel.max
      end
      raise NoSelectionsError.new("nothing selected") if result.empty?
      result
    end

    # Returns the match after *selection*, or before it when *backward*, and
    # whether the search wrapped around the buffer.
    protected def find_next_match(buffer : Buffer, selection : Selection, pattern : Pattern,
                                  backward : Bool) : {Selection, Bool}?
      first = buffer.begin
      last = buffer.end
      vm = search_vm(pattern, backward)
      wrapped = false
      if backward
        pos = buffer.iterator_at(selection.min)
        flags = RegexEngine::ExecFlags::NotInitialNull
        found = pos != first && vm.exec(first, pos, first, last, match_flags(buffer, first, pos) | flags)
        unless found
          wrapped = true
          found = vm.exec(first, last, first, last, match_flags(buffer, first, last) | flags)
        end
      else
        pos = Utf8.next(buffer.iterator_at(selection.max), last)
        found = pos != last && vm.exec(pos, last, first, last, match_flags(buffer, pos, last))
        unless found
          wrapped = true
          found = vm.exec(first, last, first, last, match_flags(buffer, first, last))
        end
      end
      return unless found
      match = vm.match
      return if match.first == last
      start = match.first
      stop = match.empty? ? match.last : Utf8.previous(match.last, match.first)
      start, stop = stop, start if backward
      {Selection.new(start.coord, stop.coord, captures: capture_texts(buffer, match.saves)), wrapped}
    end

    # Returns *result*, turned around when it runs the other way than
    # *reference*.
    protected def keep_direction(result : Selection, reference : Selection) : Selection
      return result if (result.cursor < result.anchor) == (reference.cursor < reference.anchor)
      result.moved(result.cursor, result.anchor)
    end

    # Returns the flags telling a match from *first* to *last* which of the
    # line and word boundaries there are real.
    protected def match_flags(buffer : Buffer, first : BufferIterator, last : BufferIterator) : RegexEngine::ExecFlags
      flags = RegexEngine::ExecFlags::None
      flags |= RegexEngine::ExecFlags::NotBeginOfLine unless first.coord.column.zero?
      flags |= RegexEngine::ExecFlags::NotEndOfLine unless end_of_line?(buffer, last.coord)
      flags |= RegexEngine::ExecFlags::NotBeginOfWord unless begin_of_word?(buffer, first)
      flags |= RegexEngine::ExecFlags::NotEndOfWord unless end_of_word?(buffer, last)
      flags
    end

    private def find_surrounding(buffer : Buffer, pos : BufferIterator, opening : Pattern, closing : Pattern,
                                 flags : ObjectFlags, level : Int32) : {BufferIterator, BufferIterator}?
      nestable = opening.source != closing.source
      first = last = pos
      if flags.to_begin?
        found = find_opening(buffer, pos + 1, opening, closing, level, nestable)
        return unless found
        first = flags.inner? ? found[1] : found[0]
        if flags.to_end?
          last = after_match(buffer, found[0], found[1])
          level = 0
        end
      else
        # Skip the opening match the cursor is on.
        vm = search_vm(opening)
        if vm.exec(pos, buffer.end, buffer.begin, buffer.end)
          match = vm.match
          last = after_match(buffer, match.first, match.last) if match.first == pos
        end
      end
      if flags.to_end?
        found = find_closing(buffer, last, opening, closing, level, nestable)
        return unless found
        last = Utf8.previous(flags.inner? ? found[0] : found[1], buffer.begin)
      end
      return if first > last
      {first, last}
    end

    # Returns where the search for a closing match starts after the
    # opening match from *first* to *last*, one byte on when it is empty.
    private def after_match(buffer : Buffer, first : BufferIterator, last : BufferIterator) : BufferIterator
      first == last && last != buffer.end ? last + 1 : last
    end

    private def find_opening(buffer : Buffer, pos : BufferIterator, opening : Pattern, closing : Pattern,
                             level : Int32, nestable : Bool) : {BufferIterator, BufferIterator}?
      first = buffer.begin
      last = buffer.end
      closing_vm = search_vm(closing, backward: true) if nestable
      # On the closing token of a nestable object, that object counts as
      # the one to open.
      if closing_vm && closing_vm.exec(first, pos, first, last)
        match = closing_vm.match
        pos = match.first if match.last == pos
      end
      openings = RegexEngine::MatchIterator.new(search_vm(opening, backward: true), first, pos, first, last)
      while match = openings.next_match
        if closing_vm
          level += RegexEngine::MatchIterator.new(closing_vm, match.last, pos, first, last).size
        end
        return {match.first, match.last} if !nestable || level == 0
        pos = match.first
        level -= 1
      end
    end

    private def find_closing(buffer : Buffer, pos : BufferIterator, opening : Pattern, closing : Pattern,
                             level : Int32, nestable : Bool) : {BufferIterator, BufferIterator}?
      first = buffer.begin
      last = buffer.end
      opening_vm = search_vm(opening) if nestable
      closings = RegexEngine::MatchIterator.new(search_vm(closing), pos, last, first, last)
      while match = closings.next_match
        if opening_vm
          level += RegexEngine::MatchIterator.new(opening_vm, pos, match.first, first, last).size
        end
        return {match.first, match.last} if !nestable || level == 0
        pos = match.last
        level -= 1
      end
    end

    private def search_vm(pattern : Pattern, backward : Bool = false) : RegexEngine::VM(BufferIterator)
      mode = backward ? RegexEngine::Mode[Search, Backward] : RegexEngine::Mode::Search
      RegexEngine::VM(BufferIterator).new(pattern.program(backward), mode)
    end

    private def delimiter(delimiter : Pattern | Char) : Pattern
      delimiter.is_a?(Char) ? Pattern.new("\\Q#{delimiter}") : delimiter
    end

    private def check_group(pattern : Pattern, group : Int) : Nil
      raise ArgumentError.new("invalid capture number") unless 0 <= group <= pattern.group_count
    end

    private def capture_texts(buffer : Buffer, saves : Array(BufferIterator?)) : ArrayView(String)
      texts = Array(String).new(saves.size // 2) do |index|
        from = saves[index * 2]
        to = saves[index * 2 + 1]
        from && to ? buffer.string(from.coord...to.coord) : ""
      end
      ArrayView.new(texts)
    end

    private def end_of_line?(buffer : Buffer, coord : Coord) : Bool
      buffer.end?(coord) || buffer.line_length(coord.line) == coord.column + 1
    end

    private def begin_of_word?(buffer : Buffer, it : BufferIterator) : Bool
      here = word_at?(buffer, it)
      return here if it.coord == Coord.new
      here && !word_at?(buffer, Utf8.previous(it, buffer.begin))
    end

    private def end_of_word?(buffer : Buffer, it : BufferIterator) : Bool
      return false if buffer.end?(it.coord) || it.coord == Coord.new
      word_at?(buffer, Utf8.previous(it, buffer.begin)) && !word_at?(buffer, it)
    end

    private def word_at?(buffer : Buffer, it : BufferIterator) : Bool
      last = buffer.end
      it != last && Unicode.word?(Utf8.codepoint(it, last))
    end
  end
end
