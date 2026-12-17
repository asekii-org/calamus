module Calamus
  # A problem `Syntax#diagnostics` found: a syntax error, or a node a
  # `diagnostics.scm` query captured.
  record SyntaxDiagnostic, range : Range(Coord, Coord), severity : TreeSitter::Diagnostic::Severity,
    message : String

  # A definition of the outline `Syntax#symbols` returns: *name* of *kind*
  # (the `@definition.<kind>` suffix, such as `"function"`), the text it
  # spans, its name's range and the definitions inside it.
  record SyntaxSymbol, name : String, kind : String, range : Range(Coord, Coord),
    name_range : Range(Coord, Coord), children : Array(SyntaxSymbol)

  class Syntax
    # Returns the diagnostics of every layer, sorted by position: a syntax
    # error per missing node and per innermost `ERROR` node with
    # *syntax_errors* as severity (none when `nil`), then the captures of
    # the layers' `diagnostics.scm` queries (`@diagnostic.error`,
    # `.warning`, `.information`, `.hint`, with `(#set! message "...")`).
    #
    # Raises `TreeSitter::QueryError` when a diagnostics query does not
    # compile.
    def diagnostics(*, syntax_errors : TreeSitter::Diagnostic::Severity? = :error) : Array(SyntaxDiagnostic)
      found = [] of SyntaxDiagnostic
      each_layer do |layer|
        tree = layer.tree
        query = layer.language.query(:diagnostics).try(&.query.query)
        TreeSitter::Diagnostics.collect(tree.tree.root, tree.string, query, syntax_errors: syntax_errors).each do |diagnostic|
          range = tree.source.coord(diagnostic.range.begin)...tree.source.coord(diagnostic.range.end)
          found << SyntaxDiagnostic.new(range, diagnostic.severity, diagnostic.message)
        end
      end
      found.sort_by! { |diagnostic| {diagnostic.range.begin, diagnostic.range.end} }
    end

    # Returns the outline of the root layer: the definitions of its
    # language's `tags.scm`, else of its `locals.scm` (without parameters,
    # imports and labels), nested by range. Empty without either query.
    #
    # Raises `TreeSitter::QueryError` when a query does not compile.
    def symbols : Array(SyntaxSymbol)
      layer = @root || return [] of SyntaxSymbol
      tree = layer.tree
      language = layer.language
      outlines = TreeSitter::Outline.build(tree.tree, tree.string, tags: language.tags,
        locals: language.query(:locals).try(&.query.query))
      outlines.map { |outline| symbol(tree.source, outline) }
    end

    private def symbol(text : SyntaxText, outline : TreeSitter::Outline) : SyntaxSymbol
      tag = outline.tag
      SyntaxSymbol.new(tag.name, tag.kind, text.coord(tag.range.begin)...text.coord(tag.range.end),
        text.coord(tag.name_range.begin)...text.coord(tag.name_range.end),
        outline.children.map { |child| symbol(text, child) })
    end

    # Returns the ranges of the named node holding *coord* and of its
    # ancestors in the deepest layer there, innermost first: the steps to
    # grow a selection by. Empty before a parse.
    def selection_ranges(coord : Coord) : Array(Range(Coord, Coord))
      layer = layer(coord) || return [] of Range(Coord, Coord)
      text = layer.tree.source
      TreeSitter::SelectionRanges.at(layer.tree.tree.root, text.byte(coord)).map do |range|
        text.coord(range.begin)...text.coord(range.end)
      end
    end
  end
end
