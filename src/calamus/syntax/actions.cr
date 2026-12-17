module Calamus
  class View
    # The selections before and after each `Actions::ExpandNode` step that
    # `Actions::ShrinkNode` can undo, last step last.
    @node_steps = [] of {SelectionList, SelectionList}

    protected getter node_steps : Array({SelectionList, SelectionList})
  end

  abstract struct Action
    # Returns the syntax of the view's buffer; raises `ActionError` when it
    # has none.
    private def syntax_of(view : View) : Syntax
      view.buffer.syntax || raise ActionError.new("no syntax tree for this buffer")
    end
  end

  module Actions
    # Selects the smallest node holding each selection, the smallest named
    # one with *named*. Helix `alt-o` from a cursor.
    #
    # The node actions need `require "calamus/syntax"` and raise
    # `ActionError` "no syntax tree for this buffer" without
    # `Buffer#syntax`; a selection they cannot move stays as it is.
    record SelectNode < Action, named : Bool = true do
      def call(view : View) : Nil
        syntax_of(view)
        view.last_select = self
        buffer = view.buffer
        view.selections.reselect { |sel| Selectors.node(buffer, sel, named: @named) || sel }
      end
    end

    # Selects the node around each selection, *count* times. Helix `alt-o`.
    #
    # `ShrinkNode` undoes the steps while the selections stay as they left
    # them.
    record ExpandNode < Action, count : Int32 = 1, named : Bool = true do
      def call(view : View) : Nil
        syntax_of(view)
        view.last_select = self
        buffer = view.buffer
        steps = view.node_steps
        times(@count).times do
          list = view.selections
          before = list.dup
          list.reselect { |sel| Selectors.parent_node(buffer, sel, named: @named) || sel }
          break if list == before
          steps.clear unless steps.last?.try { |step| step[1] == before && step[1].timestamp == before.timestamp }
          steps << {before, list.dup}
        end
      end
    end

    # Undoes the last `ExpandNode` step while the selections are those it
    # left, or else selects the first child node of each selection, *count*
    # times. Helix `alt-i`.
    record ShrinkNode < Action, count : Int32 = 1, named : Bool = true do
      def call(view : View) : Nil
        syntax_of(view)
        view.last_select = self
        buffer = view.buffer
        steps = view.node_steps
        times(@count).times do
          list = view.selections
          step = steps.last?
          if step && step[1] == list && step[1].timestamp == buffer.timestamp
            steps.pop
            list.set(step[0].to_a, step[0].main_index)
          else
            steps.clear
            list.reselect { |sel| Selectors.child_node(buffer, sel, named: @named) || sel }
          end
        end
      end
    end

    # Selects the next sibling node of each selection, the previous one
    # with *backward*, *count* times, extending with *extend*. Helix
    # `alt-n` and `alt-p`.
    record SelectSibling < Action, backward : Bool = false, count : Int32 = 1, named : Bool = true,
      extend : Bool = false do
      def call(view : View) : Nil
        syntax_of(view)
        view.last_select = self
        buffer = view.buffer
        count = times(@count)
        view.selections.reselect(select_mode(@extend)) do |sel|
          current = sel
          count.times do
            current = Selectors.sibling_node(buffer, current, backward: @backward, named: @named) || break
          end
          current
        end
      end
    end

    # Replaces each selection with selections of its child nodes, the named
    # ones with *named*. Helix `alt-I`.
    #
    # The first child of the main selection becomes main.
    record SelectChildren < Action, named : Bool = true do
      def call(view : View) : Nil
        syntax_of(view)
        view.last_select = self
        buffer = view.buffer
        list = view.selections
        result = [] of Selection
        main_index = 0
        list.each_with_index do |sel, index|
          main_index = result.size if index == list.main_index
          children = Selectors.children(buffer, sel, named: @named)
          children.empty? ? result << sel : result.concat(children)
        end
        list.set(result, main_index)
        list.merge_overlapping
      end
    end

    # Selects the text object of *kind* (see `Syntax#text_objects`) holding
    # each cursor, the inner one with *inner*, extending with *extend*.
    # nvim-treesitter-textobjects `select`, Helix `mi`/`ma` with tree-sitter
    # objects.
    #
    # Drops the selections without an object there; raises
    # `NoSelectionsError` when none has one.
    record SelectTextObject < Action, kind : String, inner : Bool = false, extend : Bool = false do
      def call(view : View) : Nil
        syntax_of(view)
        view.last_select = self
        buffer = view.buffer
        view.selections.reselect(select_mode(@extend)) do |sel|
          Selectors.text_object(buffer, sel, @kind, inner: @inner)
        end
      end
    end

    # Selects the *count*-th text object of *kind* starting after each
    # cursor, before it with *backward*. Helix `]f`, `[f` and the others.
    record GotoTextObject < Action, kind : String, inner : Bool = false, backward : Bool = false,
      count : Int32 = 1, extend : Bool = false do
      def call(view : View) : Nil
        syntax_of(view)
        view.last_select = self
        buffer = view.buffer
        count = times(@count)
        view.selections.reselect(select_mode(@extend)) do |sel|
          Selectors.next_text_object(buffer, sel, @kind, inner: @inner, backward: @backward, count: count) || sel
        end
      end
    end

    # Selects every definition and reference of the local symbol under the
    # main cursor (see `Syntax#references`); the one under the cursor
    # becomes main.
    #
    # Raises `ActionError` "no symbol under the cursor" when the locals
    # queries captured none there.
    record SelectReferences < Action do
      def call(view : View) : Nil
        syntax = syntax_of(view)
        list = view.selections
        cursor = list.main.cursor
        nodes = syntax.references(cursor) || raise ActionError.new("no symbol under the cursor")
        selections = nodes.map(&.selection)
        main_index = nodes.index(&.includes?(cursor)) || 0
        list.set(selections, main_index)
      end
    end
  end
end

module Calamus
  module Actions
    # Selects the first definition of the name under the main cursor
    # (`SyntaxIndex#definitions`), switching the view to its buffer, opened
    # when needed. The previous selections become a jump. LSP
    # `textDocument/definition`, Helix `gd`.
    #
    # Raises `ActionError` "no definition found" when there is none.
    record GotoDefinition < Action do
      def call(view : View) : Nil
        syntax_of(view)
        found = view.editor.syntax_index.definitions(view.buffer, view.selections.main.cursor).first? ||
                raise ActionError.new("no definition found")
        view.push_jump
        buffer = view.editor.buffers[found.path]? || view.editor.buffers.open(found.path)
        view.buffer = buffer
        range = found.range
        selection = range.begin == range.end ? Selection.new(range.begin) : Selection.new(range.begin, buffer.char_prev(range.end))
        view.selections = SelectionList.new(buffer, selection)
      end
    end

    # Renames every occurrence of the name under the main cursor to
    # *name* (`SyntaxIndex#rename`), in the view's buffer and in every
    # other buffer or file using it, opening those files. LSP
    # `textDocument/rename`.
    #
    # Each other buffer gets its own undo step. Raises `ActionError` "no
    # symbol under the cursor" when the name has no definition, and
    # `ReadOnlyError` when a buffer to change is read-only.
    record Rename < Action, name : String do
      def call(view : View) : Nil
        syntax_of(view)
        editor = view.editor
        edits = editor.syntax_index.rename(view.buffer, view.selections.main.cursor, name) ||
                raise ActionError.new("no symbol under the cursor")
        edits.each do |path, ranges|
          buffer = editor.buffers[path]? || editor.buffers.open(path)
          ranges.sort_by(&.begin).reverse_each { |range| buffer.replace(range, name) }
          buffer.commit_undo_group unless buffer.same?(view.buffer)
        end
      end
    end
  end
end
