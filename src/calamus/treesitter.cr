require "treesitter"
require "treesitter/ide"
require "treesitter/grammar_packs"
require "../calamus"

module Calamus
  struct Coord
    # Returns the coordinate at tree-sitter *point*.
    def self.new(point : TreeSitter::Point) : Coord
      new(point.row, point.column)
    end

    # Returns the tree-sitter point at this coordinate.
    def to_point : TreeSitter::Point
      TreeSitter::Point.new(@line.to_i, @column.to_i)
    end
  end

  # The text a `SyntaxTree` was parsed from: the buffer's lines at that
  # timestamp and the byte offset each one starts at.
  private struct SyntaxText
    include TreeSitter::Source

    getter lines : Array(String)
    getter starts : Array(Int32)

    def initialize(@lines : Array(String))
      @starts = Array(Int32).new(@lines.size + 1)
      offset = 0
      @starts << offset
      @lines.each { |line| @starts << (offset += line.bytesize) }
    end

    def self.new(buffer : Buffer) : SyntaxText
      new(Array.new(buffer.line_count.to_i) { |line| buffer[line] })
    end

    def byte(coord : Coord) : Int32
      line = coord.line.to_i
      return @starts.last if line >= @lines.size
      @starts.unsafe_fetch(line) + coord.column.to_i
    end

    def coord(byte : Int32) : Coord
      line = ((0...@lines.size).bsearch { |index| @starts.unsafe_fetch(index + 1) > byte } || @lines.size)
      Coord.new(line, byte - @starts[line])
    end

    def bytes(point : TreeSitter::Point) : Bytes
      line = @lines[point.row]? || return Bytes.empty
      line.to_slice[point.column..]? || Bytes.empty
    end

    def text(from : Int32, to : Int32) : String
      first = coord(from)
      last = coord(to)
      if first.line == last.line
        return @lines[first.line.to_i]?.try(&.byte_slice(first.column.to_i, (last.column - first.column).to_i)) || ""
      end
      String.build(to - from) do |io|
        (first.line.to_i..last.line.to_i).each do |line|
          text = @lines[line]? || break
          start = line == first.line.to_i ? first.column.to_i : 0
          stop = line == last.line.to_i ? last.column.to_i : text.bytesize
          io.write(text.to_slice[start, stop - start])
        end
      end
    end
  end

  # A node of a `SyntaxTree`, positioned by `Coord`s.
  #
  # A node is a value tied to its tree: it stays valid while the tree is
  # referenced, and describes the text the tree was parsed from. Nodes
  # compare equal when they are the same node of the same tree.
  struct SyntaxNode
    getter tree : SyntaxTree

    # Returns the underlying tree-sitter node.
    getter node : TreeSitter::Node

    # :nodoc:
    def initialize(@tree : SyntaxTree, @node : TreeSitter::Node)
    end

    # Returns the grammar's name for the node kind, such as `"pair"` or
    # `"{"`.
    def type : String
      @node.type
    end

    # Returns whether the node is a named node rather than anonymous
    # punctuation or a keyword.
    def named? : Bool
      @node.named?
    end

    # Returns whether the node is an extra, such as a comment.
    def extra? : Bool
      @node.extra?
    end

    # Returns whether the parser inserted the node to recover from an error;
    # it is empty.
    def missing? : Bool
      @node.missing?
    end

    # Returns whether the node is a syntax error.
    def error? : Bool
      @node.error?
    end

    # Returns whether the node is or contains a syntax error.
    def has_error? : Bool
      @node.has_error?
    end

    # Returns the coordinate of the node's first byte.
    def begin : Coord
      Coord.new(@node.start_point)
    end

    # Returns the coordinate past the node's last byte.
    def end : Coord
      Coord.new(@node.end_point)
    end

    # Returns the exclusive range of the node's text.
    def range : Range(Coord, Coord)
      self.begin...self.end
    end

    def empty? : Bool
      @node.start_byte == @node.end_byte
    end

    # Returns whether the node's text includes *coord*.
    def includes?(coord : Coord) : Bool
      self.begin <= coord < self.end
    end

    # Returns the node's text.
    def text : String
      @tree.source.text(@node.start_byte, @node.end_byte)
    end

    # Returns the selection of the node's text, from its first character to
    # its last, clamped into `#tree`'s buffer.
    #
    # An empty node selects the character at its position.
    def selection : Selection
      buffer = @tree.buffer
      first = buffer.clamp(self.begin)
      return Selection.new(first) if empty?
      Selection.new(first, buffer.clamp(buffer.char_prev(self.end)))
    end

    def parent : SyntaxNode?
      @node.parent.try { |node| wrap(node) }
    end

    def child_count : Int32
      @node.child_count
    end

    def named_child_count : Int32
      @node.named_child_count
    end

    # Returns the child at *index*, counting anonymous nodes.
    def child(index : Int) : SyntaxNode?
      @node.child(index).try { |node| wrap(node) }
    end

    # Returns the named child at *index*.
    def named_child(index : Int) : SyntaxNode?
      @node.named_child(index).try { |node| wrap(node) }
    end

    # Returns the children, or only the named ones with *named*.
    def children(*, named : Bool = false) : Array(SyntaxNode)
      result = [] of SyntaxNode
      if named
        @node.each_named_child { |node| result << wrap(node) }
      else
        @node.each_child { |node| result << wrap(node) }
      end
      result
    end

    # Returns the child in field *name*, as the grammar names it.
    def field(name : String) : SyntaxNode?
      @node.field(name).try { |node| wrap(node) }
    end

    # Returns the name of the parent's field holding this node, if any.
    def field_name : String?
      parent = @node.parent || return
      parent.child_count.times do |index|
        return parent.field_name_for_child(index) if parent.child(index) == @node
      end
    end

    # Returns the next sibling, or the next named one with *named*.
    def next_sibling(*, named : Bool = false) : SyntaxNode?
      (named ? @node.next_named_sibling : @node.next_sibling).try { |node| wrap(node) }
    end

    # Returns the previous sibling, or the previous named one with *named*.
    def previous_sibling(*, named : Bool = false) : SyntaxNode?
      (named ? @node.previous_named_sibling : @node.previous_sibling).try { |node| wrap(node) }
    end

    # Returns the smallest node inside this one that holds the text from
    # *from* to *to* (exclusive), or the smallest named one with *named*.
    # With *to* equal to *from* the node holds the character at *from*.
    def descendant(from : Coord, to : Coord = from, *, named : Bool = false) : SyntaxNode?
      first = from.to_point
      last = to.to_point
      (named ? @node.named_descendant(first, last) : @node.descendant(first, last)).try { |node| wrap(node) }
    end

    # Yields each node of the subtree, this one first, in text order.
    def each_descendant(& : SyntaxNode ->) : Nil
      @node.each_descendant { |node| yield wrap(node) }
    end

    def ==(other : SyntaxNode) : Bool
      @tree.same?(other.tree) && @node == other.node
    end

    def hash(hasher)
      hasher = @tree.hash(hasher)
      hasher = @node.start_byte.hash(hasher)
      hasher = @node.end_byte.hash(hasher)
      @node.type.hash(hasher)
    end

    def to_s(io : IO) : Nil
      io << '(' << type << ' ' << self.begin << ".." << self.end << ')'
    end

    def inspect(io : IO) : Nil
      to_s(io)
    end

    private def wrap(node : TreeSitter::Node) : SyntaxNode
      SyntaxNode.new(@tree, node)
    end
  end

  # A syntax tree of a `Buffer`'s text at one timestamp.
  #
  # The tree keeps the text it was parsed from: its nodes describe that
  # text even after the buffer changed. `#edited` follows the buffer
  # without parsing; `SyntaxParser#parse` with this tree as the old one
  # parses incrementally.
  class SyntaxTree
    getter buffer : Buffer

    # Returns the buffer's timestamp of the text the tree describes.
    getter timestamp : Int32

    getter language : TreeSitter::Language

    # Returns the underlying tree-sitter tree.
    getter tree : TreeSitter::Tree

    # Returns the exclusive line ranges whose syntax may differ from the old
    # tree this one was parsed or edited from, sorted and disjoint: every
    # line for a tree parsed without an old one.
    getter changed_lines : Array(Range(LineCount, LineCount))

    protected getter source : SyntaxText

    # The text the tree was parsed from, as one string.
    protected getter string : String { @source.lines.join }

    protected def initialize(@buffer : Buffer, @timestamp : Int32, @language : TreeSitter::Language,
                             @tree : TreeSitter::Tree, @source : SyntaxText,
                             @changed_lines : Array(Range(LineCount, LineCount)))
    end

    def root : SyntaxNode
      SyntaxNode.new(self, @tree.root)
    end

    # Returns the smallest node that holds the text from *from* to *to*
    # (exclusive), or the smallest named one with *named*. With *to* equal
    # to *from* the node holds the character at *from*.
    def node(from : Coord, to : Coord = from, *, named : Bool = false) : SyntaxNode?
      root.descendant(from, to, named: named)
    end

    # Returns whether the tree describes the buffer's current text.
    def current? : Bool
      @timestamp == @buffer.timestamp
    end

    # Returns a copy of the tree moved to the buffer's current text, without
    # parsing: nodes keep their structure and follow the edits, and
    # `#changed_lines` holds the edited lines. Returns `self` when current.
    def edited : SyntaxTree
      return self if current?
      text = SyntaxText.new(@buffer)
      tree = @tree.copy
      changed = [] of Range(LineCount, LineCount)
      @buffer.line_modifications(@timestamp).each do |modification|
        tree.edit(edit(modification, text))
        line = modification.new_line
        changed << (line...line + modification.num_added) unless modification.num_added.zero?
      end
      SyntaxTree.new(@buffer, @buffer.timestamp, @language, tree, text, changed)
    end

    # The tree-sitter edit for *modification*, applied after the edits of
    # the modifications before it: lines before it are at their new
    # offsets, lines after it at their old ones.
    private def edit(modification : LineModification, text : SyntaxText) : TreeSitter::Edit
      new_line = modification.new_line.to_i
      old_line = modification.old_line.to_i
      removed = modification.num_removed.to_i
      added = modification.num_added.to_i
      start = text.starts[new_line]
      old_size = @source.starts[old_line + removed] - @source.starts[old_line]
      new_size = text.starts[new_line + added] - start
      TreeSitter::Edit.new(start, start + old_size, start + new_size,
        TreeSitter::Point.new(new_line, 0), TreeSitter::Point.new(new_line + removed, 0),
        TreeSitter::Point.new(new_line + added, 0))
    end
  end

  # A parser of `Buffer`s for one tree-sitter language.
  #
  # ```
  # parser = Calamus::SyntaxParser.new(TreeSitter::Language.load("json"))
  # tree = parser.parse(buffer).not_nil!
  # buffer.insert(Calamus::Coord.new(0, 1), "1, ")
  # tree = parser.parse(buffer, tree).not_nil! # reuses the unchanged parts
  # ```
  class SyntaxParser
    getter language : TreeSitter::Language

    def initialize(@language : TreeSitter::Language)
      @parser = TreeSitter::Parser.new(@language)
    end

    def language=(language : TreeSitter::Language) : TreeSitter::Language
      @parser.language = @language = language
    end

    # Parses the current text of *buffer*, or only the text in *ranges*
    # (sorted, disjoint), and returns `nil` when *timeout* elapsed first.
    #
    # *old*, a tree of *buffer* in the same language, is moved to the
    # current text first (see `SyntaxTree#edited`) and its unchanged parts
    # reused; the result's `SyntaxTree#changed_lines` holds the edited lines
    # and the lines whose syntax changed. A tree of another language is
    # ignored. Raises `ArgumentError` for a tree of another buffer, or
    # `TreeSitter::Error` when tree-sitter rejects *ranges*.
    def parse(buffer : Buffer, old : SyntaxTree? = nil, *,
              ranges : Indexable(Range(Coord, Coord))? = nil, timeout : Time::Span? = nil) : SyntaxTree?
      if old
        raise ArgumentError.new("syntax tree belongs to another buffer") unless old.buffer.same?(buffer)
        old = nil unless old.language == @language
      end
      base = old.try &.edited
      text = base.try(&.source) || SyntaxText.new(buffer)
      @parser.included_regions = ranges.try { |list| list.map { |range| region(text, range) } } || [] of TreeSitter::Region
      tree = parse_text(text, base.try(&.tree), timeout) || return
      SyntaxTree.new(buffer, buffer.timestamp, @language, tree, text, changed_lines(buffer, base, tree))
    end

    private def parse_text(text : SyntaxText, old : TreeSitter::Tree?, timeout : Time::Span?) : TreeSitter::Tree?
      return @parser.parse(old) { |_byte, point| text.bytes(point) } unless timeout
      deadline = Time.instant + timeout
      @parser.parse(old, cancel: ->(_byte : Int32) { Time.instant > deadline }) { |_byte, point| text.bytes(point) }
    end

    private def region(text : SyntaxText, range : Range(Coord, Coord)) : TreeSitter::Region
      first = range.begin
      last = range.end
      TreeSitter::Region.new(text.byte(first), text.byte(last), first.to_point, last.to_point)
    end

    private def changed_lines(buffer : Buffer, base : SyntaxTree?, tree : TreeSitter::Tree) : Array(Range(LineCount, LineCount))
      return [LineCount.zero...buffer.line_count] unless base
      ranges = base.changed_lines.dup
      tree.changed_regions(base.tree).each do |region|
        last = region.end_point.column.zero? ? region.end_point.row : region.end_point.row + 1
        ranges << (LineCount.new(region.start_point.row)...LineCount.new(last.clamp(region.start_point.row + 1..)))
      end
      SyntaxParser.merge_lines(ranges)
    end

    # Sorts *ranges* and joins the overlapping and adjacent ones.
    protected def self.merge_lines(ranges : Array(Range(LineCount, LineCount))) : Array(Range(LineCount, LineCount))
      return ranges if ranges.size < 2
      ranges.sort_by!(&.begin)
      result = [ranges.first]
      ranges.each(within: 1..) do |range|
        last = result.last
        if range.begin <= last.end
          result[-1] = last.begin...Math.max(last.end, range.end)
        else
          result << range
        end
      end
      result
    end
  end

  # A capture of a `SyntaxQuery`: *node* matched the capture *name* of
  # pattern *pattern*.
  record SyntaxCapture, node : SyntaxNode, name : String, pattern : Int32

  # A match of a `SyntaxQuery` pattern and its captures.
  record SyntaxMatch, pattern : Int32, captures : Array(SyntaxCapture) do
    # Returns the first node captured as *name*.
    def [](name : String) : SyntaxNode?
      @captures.find { |capture| capture.name == name }.try(&.node)
    end

    # Returns every node captured as *name*.
    def nodes(name : String) : Array(SyntaxNode)
      @captures.compact_map { |capture| capture.node if capture.name == name }
    end
  end

  # A compiled tree-sitter query, run over `SyntaxNode`s.
  #
  # Predicates read the text the node's tree was parsed from.
  class SyntaxQuery
    getter language : TreeSitter::Language

    # Returns the underlying tree-sitter query.
    getter query : TreeSitter::Query

    # Compiles *source* for *language*. Raises `TreeSitter::QueryError` for
    # an invalid query.
    def initialize(@language : TreeSitter::Language, source : String)
      @query = TreeSitter::Query.new(@language, source)
    end

    def capture_names : Array(String)
      @query.capture_names
    end

    def pattern_count : Int32
      @query.pattern_count
    end

    # Returns the `#set!` properties of *pattern*, including those set for
    # one capture.
    def properties(pattern : Int) : Hash(String, String)
      @query.properties(pattern)
    end

    # Returns the `#set!` properties of *pattern* that apply to *capture*:
    # those set for the whole pattern and those set for *capture* with
    # `(#set! @capture key value)`, which win.
    def properties(pattern : Int, capture : String) : Hash(String, String)
      @query.properties(pattern, capture)
    end

    # Returns the `#is?` and `#is-not?` tests of *pattern*, which no run
    # checks.
    def property_predicates(pattern : Int) : Array(TreeSitter::Query::PropertyPredicate)
      @query.property_predicates(pattern)
    end

    # Returns the directives of *pattern* other than `#set!`, such as
    # `#make-range!` and `#offset!`, which no run applies.
    def directives(pattern : Int) : Array(TreeSitter::Query::Directive)
      @query.directives(pattern)
    end

    # Returns the most matches a run keeps in progress at once, `nil` for
    # tree-sitter's limit.
    def match_limit : Int32?
      @query.match_limit
    end

    # Sets `#match_limit`. Raises `ArgumentError` when *limit* is below 1.
    def match_limit=(limit : Int32?) : Int32?
      @query.match_limit = limit
    end

    # Returns whether the last run dropped matches because it reached
    # `#match_limit`.
    def exceeded_match_limit? : Bool
      @query.exceeded_match_limit?
    end

    # Returns how long a run may take before it stops early, `nil` for no
    # limit.
    def timeout : Time::Span?
      @query.timeout
    end

    # Sets `#timeout`.
    def timeout=(timeout : Time::Span?) : Time::Span?
      @query.timeout = timeout
    end

    # Returns whether the last run stopped early because it reached
    # `#timeout`.
    def timed_out? : Bool
      @query.timed_out?
    end

    # Yields the captures in *node*, in text order, limited to the nodes
    # overlapping *lines* when given. With *containing* (exclusive), only
    # matches whose captured nodes all lie within it count.
    def each_capture(node : SyntaxNode, lines : Range? = nil, *, containing : Range(Coord, Coord)? = nil,
                     & : SyntaxCapture ->) : Nil
      tree = node.tree
      @query.each_capture(node.node, tree.source, line_points(lines), containing: points(containing)) do |capture|
        yield SyntaxCapture.new(SyntaxNode.new(tree, capture.node), capture.name, capture.pattern)
      end
    end

    # Yields the matches in *node*, limited to the nodes overlapping *lines*
    # when given. With *containing* (exclusive), only matches whose captured
    # nodes all lie within it count.
    def each_match(node : SyntaxNode, lines : Range? = nil, *, containing : Range(Coord, Coord)? = nil,
                   & : SyntaxMatch ->) : Nil
      tree = node.tree
      @query.each_match(node.node, tree.source, line_points(lines), containing: points(containing)) do |match|
        captures = match.captures.map { |capture| SyntaxCapture.new(SyntaxNode.new(tree, capture.node), capture.name, capture.pattern) }
        yield SyntaxMatch.new(match.pattern, captures)
      end
    end

    private def points(range : Range(Coord, Coord)?) : Range(TreeSitter::Point, TreeSitter::Point)?
      range.try { |coords| coords.begin.to_point...coords.end.to_point }
    end

    private def line_points(lines : Range?) : Range(TreeSitter::Point, TreeSitter::Point)?
      return unless lines
      first = (lines.begin || 0).to_i
      last = lines.end.try { |line| lines.excludes_end? ? line.to_i : line.to_i + 1 } || Int32::MAX
      TreeSitter::Point.new(first, 0)...TreeSitter::Point.new(last, 0)
    end
  end
end
