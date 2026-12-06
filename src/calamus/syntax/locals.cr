module Calamus
  # A definition of a local symbol found by a locals query: *node* defines
  # *name*, of *kind* (the capture suffix, such as `"var"` for
  # `@local.definition.var`) or `nil` for a bare `@local.definition`.
  record LocalDefinition, node : SyntaxNode, name : String, kind : String?

  class Syntax
    # The scopes, definitions and references a locals query found in one
    # layer.
    private class Locals
      # Scope nodes, and whether each sees the definitions of the scopes
      # around it.
      @scopes = {} of SyntaxNode => Bool

      # Definitions by defining scope (`nil` for the whole layer) and name,
      # in text order.
      @definitions = {} of {SyntaxNode?, String} => Array(LocalDefinition)

      # The name of each definition and reference node.
      @names = {} of SyntaxNode => String

      # Reference nodes by name, in text order.
      @references = {} of String => Array(SyntaxNode)

      # Definition nodes.
      @defined = Set(SyntaxNode).new

      def initialize(query : LanguageQuery, root : SyntaxNode)
        definitions = [] of {LocalDefinition, String?}
        query.each_match(root) do |match|
          match.captures.each do |capture|
            name = capture.name
            if name == "local.scope"
              @scopes[capture.node] = !(query.property(match.pattern, "local.scope-inherits") == "false")
            elsif name == "local.reference"
              text = capture.node.text
              @names[capture.node] = text
              (@references[text] ||= [] of SyntaxNode) << capture.node
            elsif name == "local.definition" || name.starts_with?("local.definition.")
              kind = name.size > 16 ? name[17..] : nil
              text = capture.node.text
              @names[capture.node] = text
              @defined << capture.node
              placement = query.property(match.pattern, "#{name.lchop("local.")}.scope")
              definitions << {LocalDefinition.new(capture.node, text, kind), placement}
            end
          end
        end
        definitions.each do |(definition, placement)|
          scope = scope(definition.node)
          case placement
          when "parent" then scope = scope.try { |inner| parent_scope(inner) }
          when "global" then scope = nil
          end
          (@definitions[{scope, definition.name}] ||= [] of LocalDefinition) << definition
        end
        @references.each_value(&.sort_by!(&.begin))
      end

      # Returns the definition or reference node that holds *coord*.
      def symbol(coord : Coord) : SyntaxNode?
        found = nil
        @names.each_key do |node|
          next unless node.includes?(coord)
          found = node if found.nil? || node.begin > found.begin || (node.begin == found.begin && node.end < found.end)
        end
        found
      end

      # Returns the definitions of the symbol named *name* seen at *node*.
      def resolve(node : SyntaxNode, name : String) : Array(LocalDefinition)?
        each_scope(node) do |scope|
          if found = @definitions[{scope, name}]?
            return found
          end
        end
      end

      # Returns whether *node* is local: a definition, or a reference that
      # resolves to one.
      def local?(node : SyntaxNode) : Bool
        return true if @defined.includes?(node)
        name = @names[node]? || return false
        !resolve(node, name).nil?
      end

      # Returns the definition and reference nodes of the symbol at *node*,
      # in text order.
      def occurrences(node : SyntaxNode) : Array(SyntaxNode)
        name = @names[node]
        definitions = resolve(node, name)
        result = definitions.try(&.map(&.node)) || [] of SyntaxNode
        result << node if definitions.nil? && !@references[name]?.try(&.includes?(node))
        @references[name]?.try &.each do |reference|
          result << reference if resolve(reference, name).same?(definitions)
        end
        result.uniq!.sort_by!(&.begin)
      end

      # Returns the definitions seen at *node*, innermost scope first, the
      # first of each name.
      def visible(node : SyntaxNode) : Array(LocalDefinition)
        result = [] of LocalDefinition
        seen = Set(String).new
        each_scope(node) do |scope|
          @definitions.each do |(defined_in, name), definitions|
            result << definitions.first if defined_in == scope && seen.add?(name)
          end
        end
        result
      end

      # Yields the scopes around *node*, innermost first, then `nil` for the
      # whole layer, stopping after a scope that does not inherit.
      private def each_scope(node : SyntaxNode, & : SyntaxNode? ->) : Nil
        scope = scope(node)
        while scope
          yield scope
          return unless @scopes[scope]
          scope = parent_scope(scope)
        end
        yield nil
      end

      # Returns the innermost scope holding *node*, *node* included.
      private def scope(node : SyntaxNode) : SyntaxNode?
        current = node
        loop do
          return current if @scopes.has_key?(current)
          current = current.parent || return
        end
      end

      private def parent_scope(scope : SyntaxNode) : SyntaxNode?
        scope.parent.try { |parent| scope(parent) }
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
      locals.resolve(node, node.text).try &.first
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
      @locals[layer] = layer.language.query(:locals).try { |query| Locals.new(query, layer.tree.root) }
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
