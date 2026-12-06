module Calamus::Actions
  # The directions `MoveCursor` moves in.
  enum Direction
    Left
    Right
    Up
    Down
  end

  # The places `SelectWord` selects to.
  enum WordTarget
    # The start of the next word.
    NextStart
    # The end of the next word.
    NextEnd
    # The start of the previous word.
    PreviousStart
  end

  # The text objects `SelectObject` selects.
  enum TextObject
    # A word: Kakoune `w`.
    Word
    # A word of `WordType::BigWord`: Kakoune `alt-w`.
    BigWord
    # A sentence: Kakoune `s`.
    Sentence
    # A paragraph: Kakoune `p`.
    Paragraph
    # A run of whitespace: Kakoune `space`.
    Whitespace
    # A block of lines indented at least as much: Kakoune `i`.
    Indent
    # A number: Kakoune `n`.
    Number
    # An argument in a list: Kakoune `u`.
    Argument
  end

  # Moves each cursor *count* characters or lines in *direction*, leaving a
  # selection of one character unless *extend* is true. Kakoune `h` `j` `k`
  # `l`, and `H` `J` `K` `L` to extend.
  record MoveCursor < Action, direction : Direction, count : Int32 = 1, extend : Bool = false do
    def call(view : View) : Nil
      steps = times(@count)
      list = view.selections
      case @direction
      in .left?  then list.move_cursors(CharCount.new(-steps), extend: @extend)
      in .right? then list.move_cursors(CharCount.new(steps), extend: @extend)
      in .up?    then list.move_cursors(LineCount.new(-steps), tabstop: view[Options::TABSTOP], extend: @extend)
      in .down?  then list.move_cursors(LineCount.new(steps), tabstop: view[Options::TABSTOP], extend: @extend)
      end
    end
  end

  # Selects from each cursor to *target*, *count* times. Kakoune `w` `e`
  # `b`, `alt-w` `alt-e` `alt-b` for `WordType::BigWord`, and uppercase to
  # extend.
  record SelectWord < Action, target : WordTarget, word_type : WordType = WordType::Word,
    count : Int32 = 1, extend : Bool = false do
    def call(view : View) : Nil
      buffer = view.buffer
      chars = view[Options::EXTRA_WORD_CHARS]
      times(@count).times do
        view.selections.reselect(select_mode(@extend)) do |sel|
          case @target
          in .next_start?     then Selectors.to_next_word(buffer, sel, word_type: @word_type, extra_word_chars: chars)
          in .next_end?       then Selectors.to_next_word_end(buffer, sel, word_type: @word_type, extra_word_chars: chars)
          in .previous_start? then Selectors.to_previous_word(buffer, sel, word_type: @word_type, extra_word_chars: chars)
          end
        end
      end
    end
  end

  # Selects from each cursor to the *count*th next *char*, up to before it
  # unless *inclusive*, or to the previous one when *backward* is true.
  # Kakoune `f` `t`, `alt-f` `alt-t` backward, and uppercase to extend.
  record SelectToChar < Action, char : Char, count : Int32 = 1, inclusive : Bool = true,
    backward : Bool = false, extend : Bool = false do
    def call(view : View) : Nil
      view.last_select = self
      buffer = view.buffer
      view.selections.reselect(select_mode(@extend)) do |sel|
        Selectors.to_char(buffer, sel, @char, count: times(@count), inclusive: @inclusive, backward: @backward)
      end
    end
  end

  # Selects from each cursor to the end of its line. Kakoune `alt-l`, and
  # `alt-L` to extend.
  record SelectToLineEnd < Action, extend : Bool = false do
    def call(view : View) : Nil
      buffer = view.buffer
      view.selections.reselect(select_mode(@extend)) { |sel| Selectors.to_line_end(buffer, sel) }
    end
  end

  # Selects from each cursor to the start of its line. Kakoune `alt-h`, and
  # `alt-H` to extend.
  record SelectToLineBegin < Action, extend : Bool = false do
    def call(view : View) : Nil
      buffer = view.buffer
      view.selections.reselect(select_mode(@extend)) { |sel| Selectors.to_line_begin(buffer, sel) }
    end
  end

  # Extends each selection to cover its lines whole. Kakoune `x`.
  record SelectWholeLines < Action do
    def call(view : View) : Nil
      buffer = view.buffer
      view.selections.reselect { |sel| Selectors.whole_lines(buffer, sel) }
    end
  end

  # Shrinks each selection to the whole lines it covers, dropping those
  # that cover none. Kakoune `alt-x`.
  record TrimPartialLines < Action do
    def call(view : View) : Nil
      buffer = view.buffer
      view.selections.reselect { |sel| Selectors.trim_partial_lines(buffer, sel) }
    end
  end

  # Selects from each cursor to the bracket matching the one under or after
  # it, or before it when *backward* is true. Kakoune `m` `alt-m`, and
  # uppercase to extend.
  record SelectMatching < Action, backward : Bool = false, extend : Bool = false do
    def call(view : View) : Nil
      buffer = view.buffer
      pairs = view[Options::MATCHING_PAIRS]
      view.selections.reselect(select_mode(@extend)) do |sel|
        Selectors.matching(buffer, sel, backward: @backward, pairs: pairs)
      end
    end
  end

  # Selects the whole buffer. Kakoune `%`.
  record SelectAll < Action do
    def call(view : View) : Nil
      view.selections.select_all
    end
  end

  # Selects the *object* around each selection, its contents only when
  # *inner*, or the part from the selection to its *side*; *count* reaches
  # outer levels.
  #
  # With *nested*, it selects every object inside the selections instead,
  # and *side* and *extend* do not apply. Kakoune `alt-i` and `alt-a`, `[`
  # `]` and `{` `}` for a side, `alt-I` and `alt-A` for nested objects.
  record SelectObject < Action, object : TextObject, inner : Bool = false, side : ObjectSide = ObjectSide::Both,
    extend : Bool = false, nested : Bool = false, count : Int32 = 1 do
    def call(view : View) : Nil
      view.last_select = self
      list = view.selections
      if @nested
        list.set(nested(view, list))
      else
        buffer = view.buffer
        list.reselect(select_mode(@extend)) { |sel| object_at(view, buffer, sel) }
      end
    end

    private def object_at(view : View, buffer : Buffer, sel : Selection) : Selection?
      count = times(@count)
      case @object
      in .word?       then Selectors.word(buffer, sel, inner: @inner, side: @side, extra_word_chars: view[Options::EXTRA_WORD_CHARS])
      in .big_word?   then Selectors.word(buffer, sel, inner: @inner, side: @side, word_type: WordType::BigWord, extra_word_chars: view[Options::EXTRA_WORD_CHARS])
      in .sentence?   then Selectors.sentence(buffer, sel, inner: @inner, side: @side, count: count)
      in .paragraph?  then Selectors.paragraph(buffer, sel, inner: @inner, side: @side, count: count)
      in .whitespace? then Selectors.whitespaces(buffer, sel, inner: @inner, side: @side)
      in .indent?     then Selectors.indent(buffer, sel, inner: @inner, side: @side, tabstop: view[Options::TABSTOP])
      in .number?     then Selectors.number(buffer, sel, inner: @inner, side: @side)
      in .argument?   then Selectors.argument(buffer, sel, inner: @inner, side: @side, count: count)
      end
    end

    private def nested(view : View, list : SelectionList) : Array(Selection)
      case @object
      in .word?       then Selectors.nested_words(list, inner: @inner, extra_word_chars: view[Options::EXTRA_WORD_CHARS])
      in .big_word?   then Selectors.nested_words(list, inner: @inner, word_type: WordType::BigWord, extra_word_chars: view[Options::EXTRA_WORD_CHARS])
      in .sentence?   then Selectors.nested_sentences(list, inner: @inner)
      in .paragraph?  then Selectors.nested_paragraphs(list, inner: @inner)
      in .whitespace? then Selectors.nested_whitespaces(list, inner: @inner)
      in .indent?     then Selectors.nested_indents(list, inner: @inner, tabstop: view[Options::TABSTOP])
      in .number?     then Selectors.nested_numbers(list, inner: @inner)
      in .argument?   then Selectors.nested_arguments(list, inner: @inner)
      end
    end
  end

  # Selects the text around each selection between *opening* and *closing*,
  # which defaults to *opening*: brackets, quotes or patterns. Takes the
  # same options as `SelectObject`. Kakoune `alt-i` and `alt-a` with a
  # bracket, quote or `c` for patterns.
  #
  # ```
  # view.run(Calamus::Actions::SelectSurrounding.new('(', ')', inner: true))
  # ```
  record SelectSurrounding < Action, opening : Pattern | Char, closing : Pattern | Char | Nil = nil,
    inner : Bool = false, side : ObjectSide = ObjectSide::Both, extend : Bool = false,
    nested : Bool = false, count : Int32 = 1 do
    def call(view : View) : Nil
      view.last_select = self
      list = view.selections
      closing = @closing || @opening
      if @nested
        list.set(Selectors.nested_surroundings(list, @opening, closing, inner: @inner, count: times(@count)))
      else
        buffer = view.buffer
        list.reselect(select_mode(@extend)) do |sel|
          Selectors.surrounding(buffer, sel, @opening, closing, inner: @inner, side: @side, count: times(@count))
        end
      end
    end
  end

  # Runs the last `SelectToChar`, `SelectObject` or `SelectSurrounding`
  # again, or does nothing when there was none. Kakoune `alt-.`.
  record RepeatLastSelect < Action do
    def call(view : View) : Nil
      view.last_select.try { |action| view.run(action) }
    end
  end

  # Splits each selection into its lines, *count* lines at a time. Kakoune
  # `alt-s`.
  record SplitLines < Action, count : Int32 = 1 do
    def call(view : View) : Nil
      view.selections.split_lines(times(@count))
    end
  end

  # Replaces each selection with a selection of each of its ends. Kakoune
  # `alt-S`.
  record SelectBoundaries < Action do
    def call(view : View) : Nil
      view.selections.select_boundaries
    end
  end

  # Shrinks each selection to exclude whitespace at its ends. Kakoune `_`.
  record Trim < Action do
    def call(view : View) : Nil
      view.selections.trim
    end
  end

  # Adds a copy of each selection on the *count* next lines where it fits,
  # or the previous ones when *backward* is true. Kakoune `C`, and `alt-C`
  # backward.
  record CopyToNextLines < Action, count : Int32 = 1, backward : Bool = false do
    def call(view : View) : Nil
      view.selections.copy_to_next_lines(times(@count), backward: @backward, tabstop: view[Options::TABSTOP])
    end
  end

  # Repeats each selection *count* times, each copy over the same text.
  # Kakoune `+`.
  record Duplicate < Action, count : Int32 = 2 do
    def call(view : View) : Nil
      view.selections.duplicate(Math.max(@count, 2))
    end
  end

  # Reduces each selection to its cursor. Kakoune `;`.
  record Collapse < Action do
    def call(view : View) : Nil
      view.selections.collapse
    end
  end

  # Swaps the anchor and cursor of each selection. Kakoune `alt-;`.
  record Flip < Action do
    def call(view : View) : Nil
      view.selections.flip
    end
  end

  # Puts the cursor of each selection after its anchor. Kakoune `alt-:`.
  record EnsureForward < Action do
    def call(view : View) : Nil
      view.selections.ensure_forward
    end
  end

  # Merges selections that follow each other without a gap. Kakoune
  # `alt-_`.
  record MergeConsecutive < Action do
    def call(view : View) : Nil
      list = view.selections
      list.ensure_forward
      list.merge_consecutive
    end
  end

  # Merges selections that share characters. Kakoune `alt-+`.
  record MergeOverlapping < Action do
    def call(view : View) : Nil
      list = view.selections
      list.ensure_forward
      list.merge_overlapping
    end
  end

  # Keeps only the selection at *index*, or the main one. Kakoune `,`.
  #
  # Raises `IndexError` when *index* is out of range.
  record KeepSelection < Action, index : Int32? = nil do
    def call(view : View) : Nil
      list = view.selections
      index = @index || list.main_index
      raise IndexError.new("invalid selection index: #{index}") unless 0 <= index < list.size
      list.keep_only(index)
    end
  end

  # Removes the selection at *index*, or the main one. Kakoune `alt-,`.
  #
  # Raises `IndexError` when *index* is out of range, and
  # `NoSelectionsError` for the last selection.
  record RemoveSelection < Action, index : Int32? = nil do
    def call(view : View) : Nil
      list = view.selections
      list.delete_at(@index || list.main_index)
    end
  end

  # Makes the selection *count* places after the main one the main
  # selection, or before it when *backward* is true. Kakoune `)`, and `(`
  # backward.
  record RotateSelections < Action, count : Int32 = 1, backward : Bool = false do
    def call(view : View) : Nil
      view.selections.rotate_main(times(@count), backward: @backward)
    end
  end
end
