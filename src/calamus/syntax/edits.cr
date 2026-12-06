module Calamus
  module Selectors
    # Returns the selection of the bracket the syntax tree pairs with the
    # one under the cursor of *selection*, or else of the closing bracket of
    # the smallest node around the cursor that starts and ends with a pair;
    # `nil` when there is none or without `Buffer#syntax`. Helix `mm`.
    #
    # *pairs* alternates opening and closing characters, like
    # `Options::MATCHING_PAIRS`. Brackets inside strings and comments are
    # not paired with code.
    def matching_node(buffer : Buffer, selection : Selection, *,
                      pairs : Indexable(Char) = DEFAULT_MATCHING_PAIRS) : Selection?
      cursor = selection.cursor
      node = buffer.syntax.try(&.node(cursor)) || return
      found = Selectors.matching_node(buffer, node, cursor, pairs) || return
      Selection.new(found)
    end

    protected def self.matching_node(buffer : Buffer, node : SyntaxNode, cursor : Coord,
                                     pairs : Indexable(Char)) : Coord?
      current = node
      while current
        if current.named? && (last = Selectors.pair_end(buffer, current, pairs))
          return last == cursor ? current.begin : last
        end
        if char = Selectors.bracket(buffer, current)
          if index = pairs.index(char)
            if index.even? && index + 1 < pairs.size
              found = Selectors.pair_partner(buffer, current, char, pairs[index + 1], backward: false)
              return found if found
            elsif index.odd?
              found = Selectors.pair_partner(buffer, current, char, pairs[index - 1], backward: true)
              return found if found
            end
          end
        end
        current = current.parent
      end
    end

    # Returns the last character of *node* when *node* starts with an
    # opening character of *pairs* and ends with its closing one.
    protected def self.pair_end(buffer : Buffer, node : SyntaxNode, pairs : Indexable(Char)) : Coord?
      return if node.empty?
      last = buffer.char_prev(node.end)
      return if last <= node.begin
      open = Selectors.char_at(buffer, node.begin)
      close = Selectors.char_at(buffer, last)
      pairs.each_slice(2) { |pair| return last if pair.size == 2 && pair[0] == open && pair[1] == close }
    end

    # Returns the character of *node* when it holds a single one.
    protected def self.bracket(buffer : Buffer, node : SyntaxNode) : Char?
      return if node.empty? || buffer.char_next(node.begin) != node.end
      Selectors.char_at(buffer, node.begin)
    end

    protected def self.char_at(buffer : Buffer, coord : Coord) : Char
      Char::Reader.new(buffer[coord.line], pos: coord.column.to_i).current_char
    end

    protected def self.pair_partner(buffer : Buffer, node : SyntaxNode, own : Char, partner : Char, *,
                                    backward : Bool) : Coord?
      depth = 0
      sibling = backward ? node.previous_sibling : node.next_sibling
      while sibling
        if char = Selectors.bracket(buffer, sibling)
          if char == partner
            return sibling.begin if depth == 0
            depth -= 1
          elsif char == own
            depth += 1
          end
        end
        sibling = backward ? sibling.previous_sibling : sibling.next_sibling
      end
    end
  end

  module Actions
    private module NodeEdits
      # A replacement of node texts for one selection: *ranges* get *texts*,
      # and the selection then covers the new text of range *selected*.
      record NodeEdit, index : Int32, ranges : Array(Range(Coord, Coord)), texts : Array(String),
        selected : Int32, reversed : Bool

      # Applies *edits* at once and selects their results; selections without
      # an edit, or whose edit overlaps an earlier one, follow the changes.
      def apply_node_edits(view : View, edits : Array(NodeEdit)) : Nil
        return if edits.empty?
        buffer = view.buffer
        list = view.selections
        selections = list.to_a
        main_index = list.main_index
        edits.sort_by! { |edit| edit.ranges.first.begin }
        kept = [] of NodeEdit
        shared = {} of Int32 => Int32
        edits.each do |edit|
          last = kept.last?
          if last.nil? || last.ranges.last.end <= edit.ranges.first.begin
            kept << edit
          elsif last.ranges == edit.ranges
            shared[edit.index] = kept.size - 1
          end
        end
        ranges = kept.flat_map(&.ranges)
        texts = kept.flat_map(&.texts)
        stamp = buffer.timestamp
        buffer.replace(ranges, texts)
        buffer.update_ranges(selections, stamp)
        offset = 0
        results = kept.map do |edit|
          range = ranges[offset + edit.selected]
          offset += edit.ranges.size
          selection = Selectors.range_selection(buffer, range)
          edit.reversed ? Selection.new(selection.cursor, selection.anchor) : selection
        end
        kept.each_with_index { |edit, index| selections[edit.index] = results[index] }
        shared.each { |index, result| selections[index] = results[result] }
        list.set(selections, main_index)
        list.merge_overlapping
      end
    end

    # Swaps the node of each selection with its next sibling node, its
    # previous one with *backward*, *count* times; each selection then
    # covers the moved node. A node without such a sibling swaps its
    # nearest ancestor that has one.
    #
    # Selections whose swap overlaps an earlier selection's follow the
    # changes instead.
    record SwapNode < Action, backward : Bool = false, count : Int32 = 1, named : Bool = true do
      include NodeEdits

      def call(view : View) : Nil
        times(@count).times do
          syntax = syntax_of(view)
          buffer = view.buffer
          edits = [] of NodeEdit
          view.selections.each_with_index do |sel, index|
            from, to = Selectors.node_span(buffer, sel)
            node = syntax.node(from, to, named: @named)
            sibling = nil
            while node
              sibling = @backward ? node.previous_sibling(named: @named) : node.next_sibling(named: @named)
              break if sibling
              node = node.parent
            end
            next unless node && sibling
            first, second = @backward ? {sibling, node} : {node, sibling}
            edits << NodeEdit.new(index, [first.range, second.range], [second.text, first.text],
              @backward ? 0 : 1, sel.cursor < sel.anchor)
          end
          break if edits.empty?
          apply_node_edits(view, edits)
        end
      end
    end

    # Replaces the parent node of each selection's node with that node,
    # *count* times; each selection then covers the raised node.
    record RaiseNode < Action, count : Int32 = 1, named : Bool = true do
      include NodeEdits

      def call(view : View) : Nil
        times(@count).times do
          syntax = syntax_of(view)
          buffer = view.buffer
          edits = [] of NodeEdit
          view.selections.each_with_index do |sel, index|
            from, to = Selectors.node_span(buffer, sel)
            node = syntax.node(from, to, named: @named) || next
            parent = syntax.enclosing_node(node.begin, node.end, named: @named) || next
            edits << NodeEdit.new(index, [parent.range], [node.text], 0, sel.cursor < sel.anchor)
          end
          break if edits.empty?
          apply_node_edits(view, edits)
        end
      end
    end

    # Deletes the node of each selection, yanking it into *register*
    # unless *yank* is false, like `SelectNode` then `Delete`.
    record DeleteNode < Action, register : Char = '"', yank : Bool = true, named : Bool = true do
      def call(view : View) : Nil
        view.run(SelectNode.new(@named))
        view.run(Delete.new(@register, @yank))
      end
    end

    # Selects the bracket matching each cursor's by the syntax tree
    # (`Selectors.matching_node`), extending with *extend*; selections
    # without one stay. Helix `mm`.
    record SelectMatchingNode < Action, extend : Bool = false do
      def call(view : View) : Nil
        syntax_of(view)
        view.last_select = self
        buffer = view.buffer
        pairs = view[Options::MATCHING_PAIRS]
        view.selections.reselect(select_mode(@extend)) do |sel|
          Selectors.matching_node(buffer, sel, pairs: pairs) || sel
        end
      end
    end
  end
end
