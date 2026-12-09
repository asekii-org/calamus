module Calamus
  # A definition of a local symbol found by a locals query: *node* defines
  # *name*, of *kind* (the capture suffix, such as `"var"` for
  # `@local.definition.var`) or `nil` for a bare `@local.definition`.
  record LocalDefinition, node : SyntaxNode, name : String, kind : String?

  class Syntax
    # The scopes, definitions and references a locals query found in one
    # layer, in calamus coordinates and nodes.
    private class Locals
      def initialize(query : TreeSitter::Query, @tree : SyntaxTree)
        @locals = TreeSitter::Locals.new(query, @tree.tree.root, @tree.source)
      end

      # Returns the innermost definition or reference including *coord*,
      # its end excluded.
      def symbol(coord : Coord) : SyntaxNode?
        point = coord.to_point
        node = @locals.symbol(point) || return
        wrap(node) if point < node.end_point
      end

      # Returns whether *node* is a definition or a reference resolving to
      # one.
      def local?(node : SyntaxNode) : Bool
        !@locals.definition(node.node).nil?
      end

      # Returns the definition and reference nodes of the symbol at *node*,
      # in text order.
      def occurrences(node : SyntaxNode) : Array(SyntaxNode)
        @locals.references(node.node).map { |found| wrap(found) }
      end

      # Returns the first definition, in text order, of the symbol at
      # *node*.
      def first_definition(node : SyntaxNode) : LocalDefinition?
        definition = @locals.definition(node.node) || return
        if definition.node == node.node
          @locals.references(node.node).each do |found|
            other = @locals.definition(found)
            break definition = other if other && other.node == found
          end
        end
        wrap(definition)
      end

      # Returns the definitions visible at *node*, innermost scope first,
      # one for each name.
      def visible(node : SyntaxNode) : Array(LocalDefinition)
        @locals.definitions(node.node).map { |definition| wrap(definition) }
      end

      private def wrap(node : TreeSitter::Node) : SyntaxNode
        SyntaxNode.new(@tree, node)
      end

      private def wrap(definition : TreeSitter::Locals::Definition) : LocalDefinition
        LocalDefinition.new(wrap(definition.node), definition.name, definition.kind)
      end
    end

    @locals = {} of SyntaxLayer => Locals?

    # Returns the definitions and references of the local symbol at
    # *coord*, in text order, or `nil` when no locals query captured a
    # symbol there.
    #
    # The definitions are those of the innermost scope around *coord* that
    # defines the name; the references those resolving to them. A symbol
    # without definition gathers the references without one. Raises
    # `TreeSitter::QueryError` when a locals query does not compile.
    def references(coord : Coord) : Array(SyntaxNode)?
      locals, node = symbol(coord) || return
      locals.occurrences(node)
    end

    # Returns the first definition of the local symbol at *coord*, or `nil`
    # when there is none.
    def definition(coord : Coord) : LocalDefinition?
      locals, node = symbol(coord) || return
      locals.first_definition(node)
    end

    # Returns the local definitions seen at *coord*, innermost scope first,
    # one for each name.
    def definitions(coord : Coord) : Array(LocalDefinition)
      layer = layer(coord) || return [] of LocalDefinition
      locals = locals(layer) || return [] of LocalDefinition
      node = layer.tree.node(coord) || return [] of LocalDefinition
      locals.visible(node)
    end

    private def symbol(coord : Coord) : {Locals, SyntaxNode}?
      layer = layer(coord) || return
      locals = locals(layer) || return
      node = locals.symbol(coord) || return
      {locals, node}
    end

    private def locals(layer : SyntaxLayer) : Locals?
      return @locals[layer] if @locals.has_key?(layer)
      @locals[layer] = layer.language.query(:locals).try { |query| Locals.new(query.query.query, layer.tree) }
    end
  end

  module Completers
    # Completes the word before the main cursor with the local definitions
    # the buffer's syntax sees at the cursor, best matches first and inner
    # scopes first among equal matches, each with its definition kind as
    # info.
    #
    # Needs `require "calamus/syntax"` and a buffer with a
    # `Buffer#syntax` whose language has a locals query.
    record Locals < Completer do
      def complete(view : View) : Completion?
        buffer = view.buffer
        cursor = view.selections.main.cursor
        line = buffer[cursor.line]
        column = cursor.column.to_i
        extra = buffer[Options::EXTRA_WORD_CHARS]
        return if column.zero? || !Unicode.word?(Completers.char_before(line, column), extra)
        syntax = buffer.syntax || return
        start, _ = Completers.word_start(line, column, extra)
        prefix = line.byte_slice(start, column - start)
        matches = [] of {RankedMatch, String?}
        syntax.definitions(buffer.char_prev(cursor)).each_with_index do |definition, index|
          next if definition.name == prefix
          match = RankedMatch.match(definition.name, prefix) || next
          match.input_sequence_number = index
          matches << {match, definition.kind}
        end
        return if matches.empty?
        matches.sort! { |a, b| a[0] <=> b[0] }
        candidates = matches.first(MAX_CANDIDATES).map { |match, kind| Completion::Candidate.new(match.candidate, kind) }
        Completion.new(candidates, Coord.new(cursor.line, start)...cursor)
      end
    end
  end
end
