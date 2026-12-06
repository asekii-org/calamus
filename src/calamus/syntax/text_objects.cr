module Calamus
  class Syntax
    # Returns the text objects of *kind* (`"function"`, `"parameter"`, …)
    # that the textobjects queries of every layer find, the inner ones with
    # *inner*, as exclusive ranges sorted by start, larger ones first.
    #
    # Several nodes captured under one name in a match (`(comment)+
    # @comment.outer`) form one object, from the first to the last. A
    # `(#make-range! "function.inner" @_start @_end)` directive makes an
    # object from the start of `@_start` to the end of `@_end`. Raises
    # `TreeSitter::QueryError` when a textobjects query does not compile.
    def text_objects(kind : String, *, inner : Bool = false) : Array(Range(Coord, Coord))
      (@text_objects[{kind, inner}] ||= find_text_objects("#{kind}.#{inner ? "inner" : "outer"}")).dup
    end

    @text_objects = {} of {String, Bool} => Array(Range(Coord, Coord))

    private def find_text_objects(name : String) : Array(Range(Coord, Coord))
      found = Set(Range(Coord, Coord)).new
      each_layer do |layer|
        query = layer.language.query(:textobjects) || next
        query.query.each_match(layer.tree.root) do |match|
          nodes = match.captures.compact_map { |capture| capture.node if query.translate(capture.name) == name }
          found << (nodes.min_of(&.begin)...nodes.max_of(&.end)) unless nodes.empty?
          query.query.directives(match.pattern).each do |directive|
            next unless directive.name == "make-range!" && directive.captures.size == 2
            next unless directive.values.first?.try { |value| query.translate(value) } == name
            first = match.nodes(directive.captures[0])
            last = match.nodes(directive.captures[1])
            next if first.empty? || last.empty?
            found << (first.min_of(&.begin)...last.max_of(&.end))
          end
        end
      end
      found.to_a.sort! { |a, b| a.begin == b.begin ? b.end <=> a.end : a.begin <=> b.begin }
    end
  end
end
