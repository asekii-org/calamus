module Calamus
  class Syntax
    # Returns the layers that parsed the text from *from* to *to*
    # (exclusive), deepest first.
    def layers(from : Coord, to : Coord = from) : Array(SyntaxLayer)
      found = [] of SyntaxLayer
      each_layer { |layer| found << layer if layer.includes?(from, to) }
      found.sort_by! { |layer| -layer.depth }
    end

    # Returns the smallest node holding more than the text from *from* to
    # *to* (exclusive), the smallest named one with *named*, climbing from
    # injected layers into the layers around them.
    def enclosing_node(from : Coord, to : Coord = from, *, named : Bool = false) : SyntaxNode?
      layers(from, to).each do |layer|
        node = layer.tree.node(from, to, named: named)
        while node && node.begin == from && node.end == to
          node = parent(node, named)
        end
        return node if node
      end
    end

    # Returns the children of the smallest node holding the text from
    # *from* to *to* (exclusive), the named ones with *named*.
    #
    # When that node holds more than the text, only the children
    # overlapping the text are returned, or all of them when none does.
    def child_nodes(from : Coord, to : Coord = from, *, named : Bool = false) : Array(SyntaxNode)
      node = node(from, to, named: named) || return [] of SyntaxNode
      children = node.children(named: named)
      return children if node.begin == from && node.end == to
      overlapping = children.select { |child| child.begin < Math.max(to, from) && from < child.end }
      overlapping.empty? ? children : overlapping
    end

    # Returns the sibling after (before with *backward*) the smallest node
    # holding the text from *from* to *to* (exclusive), or else the sibling
    # of the nearest node around it that has one.
    def sibling_node(from : Coord, to : Coord = from, *, backward : Bool = false,
                     named : Bool = false) : SyntaxNode?
      node = node(from, to, named: named)
      while node
        sibling = backward ? node.previous_sibling(named: named) : node.next_sibling(named: named)
        return sibling if sibling
        node = node.parent
      end
    end

    private def parent(node : SyntaxNode, named : Bool) : SyntaxNode?
      parent = node.parent
      while parent && named && !parent.named?
        parent = parent.parent
      end
      parent
    end
  end

  module Selectors
    # Returns the selection of the smallest node holding *selection*, the
    # smallest named one with *named*, or `nil` without `Buffer#syntax`.
    #
    # The node selectors read both ends of *selection* and keep its
    # direction. They need `require "calamus/syntax"`.
    def node(buffer : Buffer, selection : Selection, *, named : Bool = true) : Selection?
      from, to = Selectors.node_span(buffer, selection)
      node = buffer.syntax.try(&.node(from, to, named: named)) || return
      Selectors.node_selection(node, selection)
    end

    # Returns the selection of the smallest node holding more than
    # *selection*, as `Syntax#enclosing_node`.
    def parent_node(buffer : Buffer, selection : Selection, *, named : Bool = true) : Selection?
      from, to = Selectors.node_span(buffer, selection)
      node = buffer.syntax.try(&.enclosing_node(from, to, named: named)) || return
      Selectors.node_selection(node, selection)
    end

    # Returns the selection of the first of `Syntax#child_nodes` of
    # *selection*, or `nil` when there is none.
    def child_node(buffer : Buffer, selection : Selection, *, named : Bool = true) : Selection?
      from, to = Selectors.node_span(buffer, selection)
      node = buffer.syntax.try(&.child_nodes(from, to, named: named).first?) || return
      Selectors.node_selection(node, selection)
    end

    # Returns the selection of the next (previous with *backward*) sibling
    # node of *selection*, as `Syntax#sibling_node`.
    def sibling_node(buffer : Buffer, selection : Selection, *, backward : Bool = false,
                     named : Bool = true) : Selection?
      from, to = Selectors.node_span(buffer, selection)
      node = buffer.syntax.try(&.sibling_node(from, to, backward: backward, named: named)) || return
      Selectors.node_selection(node, selection)
    end

    # Returns the selections of `Syntax#child_nodes` of *selection*, in text
    # order; empty when there are none.
    def children(buffer : Buffer, selection : Selection, *, named : Bool = true) : Array(Selection)
      from, to = Selectors.node_span(buffer, selection)
      nodes = buffer.syntax.try(&.child_nodes(from, to, named: named)) || return [] of Selection
      nodes.map { |node| Selectors.node_selection(node, selection) }
    end

    # Returns the smallest text object of *kind* (see `Syntax#text_objects`)
    # holding the cursor of *selection*, or `nil` when there is none.
    #
    # The selection starts at the object's start and ends on its last
    # character.
    def text_object(buffer : Buffer, selection : Selection, kind : String, *, inner : Bool = false) : Selection?
      cursor = selection.cursor
      objects = buffer.syntax.try(&.text_objects(kind, inner: inner)) || return
      found = objects.select { |range| range.begin <= cursor && cursor < range.end }.last?
      found.try { |range| Selectors.range_selection(buffer, range) }
    end

    # Returns the *count*-th text object of *kind* starting after the end
    # of *selection* (before its start with *backward*), the outer one
    # when several start at the same place, or `nil` when there are fewer.
    def next_text_object(buffer : Buffer, selection : Selection, kind : String, *, inner : Bool = false,
                         backward : Bool = false, count : Int = 1) : Selection?
      objects = buffer.syntax.try(&.text_objects(kind, inner: inner)) || return
      starts = objects.uniq(&.begin)
      starts = if backward
                 starts.select { |range| range.begin < selection.min }.reverse!
               else
                 starts.select { |range| range.begin > selection.max }
               end
      starts[{count, 1}.max - 1]?.try { |range| Selectors.range_selection(buffer, range) }
    end

    # Returns the start and the exclusive end of the text *selection*
    # covers.
    protected def self.node_span(buffer : Buffer, selection : Selection) : {Coord, Coord}
      {selection.min, buffer.char_next(selection.max)}
    end

    # Returns the selection of *node*, in the direction of *selection*.
    protected def self.node_selection(node : SyntaxNode, selection : Selection) : Selection
      result = node.selection
      selection.cursor < selection.anchor ? Selection.new(result.cursor, result.anchor) : result
    end

    protected def self.range_selection(buffer : Buffer, range : Range(Coord, Coord)) : Selection
      return Selection.new(buffer.clamp(range.begin)) if range.begin >= range.end
      Selection.new(buffer.clamp(range.begin), buffer.clamp(buffer.char_prev(range.end)))
    end
  end
end
