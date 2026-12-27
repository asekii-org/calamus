require "docutil"

module Calamus::Markdown
  # A block of a parsed Markdown document. :nodoc:
  class Node
    enum Kind
      Document
      Paragraph
      Heading
      Rule
      Code
      Quote
      List
      Item
      Table
      Definitions
      Term
      Description
      Column
    end

    getter kind : Kind
    getter children = [] of Node
    # The source line a top-level block starts on, counted from 0, where the parser reports it.
    property line : Int32? = nil
    property parent : Node? = nil
    property spans = [] of DocUtil::Span
    property level = 0
    property language : String? = nil
    # Collects the text of a code block, which arrives in pieces.
    getter code_text : IO::Memory { IO::Memory.new }
    property? coded = false
    property? ordered = false
    property start = 1
    property aligns = [] of DocUtil::Align
    property? header = true
    property label : String? = nil
    getter rows = [] of Array(Array(DocUtil::Span))

    def initialize(@kind : Kind)
    end

    # Returns the text of a code block.
    def code : String
      @code_text.try(&.to_s) || ""
    end

    # Replaces the text of a code block.
    def code=(text : String) : Nil
      @code_text = IO::Memory.new.tap(&.<<(text))
    end

    # Returns the sibling before this node, or nil.
    def previous : Node?
      siblings = parent.try(&.children) || return nil
      i = siblings.index(&.same?(self)) || return nil
      i > 0 ? siblings[i - 1] : nil
    end

    # Returns the sibling after this node, or nil.
    def next : Node?
      siblings = parent.try(&.children) || return nil
      i = siblings.index(&.same?(self)) || return nil
      siblings[i + 1]?
    end

    # Returns whether this node is a paragraph glamour renders inline, inside a list item or a definition.
    def inline? : Bool
      kind.paragraph? && (parent.try(&.kind.item?) || parent.try(&.kind.term?) || parent.try(&.kind.description?) || false)
    end

    # Returns whether a list encloses this node.
    def in_list? : Bool
      node = parent
      while node
        return true if node.kind.list?
        node = node.parent
      end
      false
    end
  end

  # The methods both kinds of docutil builder share. :nodoc:
  module NodeMethods
    def locate(node : Node, line : Int32) : Nil
      node.line = line
    end

    def remove(parent : Node, child : Node) : Nil
      parent.children.reject!(&.same?(child))
      child.parent = nil
    end

    def heading(level : Int32, spans : Array(DocUtil::Span)) : Node
      Node.new(:heading).tap do |n|
        n.level = level
        n.spans = spans
      end
    end

    def rule : Node
      Node.new(:rule)
    end

    def text(node : Node, spans : Array(DocUtil::Span)) : Nil
      node.spans = spans
    end
  end

  # Builds `Node` trees for docutil's Markdown parser. :nodoc:
  class TreeBuilder < DocUtil::Markdown::Builder(Node)
    include NodeMethods

    # Returns the document tree of *input*.
    def self.parse(input : String) : Node
      root = Node.new(:document)
      DocUtil::Markdown::Parser.new(new, root).feed(input)
      root
    end

    def add(parent : Node, child : Node) : Nil
      child.parent = parent
      parent.children << child
    end

    def code(language : String?) : Node
      Node.new(:code).tap(&.language = language)
    end

    def append(block : Node, text : String) : Nil
      block.code_text << text
      block.coded = true
    end

    def bytesize(block : Node) : Int32
      block.code_text.bytesize
    end

    def truncate(block : Node, size : Int32) : Nil
      block.code = block.code.byte_slice(0, size)
    end

    def quote : Node
      Node.new(:quote)
    end

    def text : Node
      Node.new(:paragraph)
    end

    def list(ordered : Bool, start : Int32) : Node
      Node.new(:list).tap do |n|
        n.ordered = ordered
        n.start = start
      end
    end

    def item(tight : Bool) : Node
      Node.new(:item)
    end

    def tight(list : Node, items : Array(Node), tight : Bool) : Nil
    end

    def table(aligns : Array(DocUtil::Align)) : Node
      Node.new(:table).tap(&.aligns = aligns)
    end

    def add_row(table : Node, cells : Array(Array(DocUtil::Span))) : Nil
      table.rows << cells
    end

    def rows(table : Node) : Int32
      table.rows.size
    end

    def truncate_rows(table : Node, rows : Int32) : Nil
      table.rows.pop(table.rows.size - rows)
    end
  end

  # The block methods of docutil's whole-document parsers, building `Node` trees. :nodoc:
  module BlockNodes
    include NodeMethods

    def add(parent : Node, child : Node) : Nil
      adopt(parent, [child])
    end

    def text(spans : Array(DocUtil::Span)) : Node
      Node.new(:paragraph).tap(&.spans = spans)
    end

    def code(text : String, language : String) : Node
      Node.new(:code).tap do |n|
        n.code = text.chomp
        n.coded = true
        n.language = language.presence
      end
    end

    def column(children : Array(Node), gap : Int32) : Node
      adopt(Node.new(:column), children)
    end

    def quote(children : Array(Node), attribution : Node?) : Node
      adopt(Node.new(:quote), attribution ? children + [attribution] : children)
    end

    def list(items : Array(Node), tight : Bool, ordered : Bool, start : Int32,
             enumerator : DocUtil::Enumerator, delimiter : DocUtil::Delimiter) : Node
      list = Node.new(:list)
      list.ordered = ordered
      list.start = start
      items.each_with_index do |content, i|
        item = adopt(Node.new(:item), [content])
        item.label = Markdown.enumerate(start + i, enumerator) if ordered && !enumerator.arabic?
        adopt(list, [item])
      end
      list
    end

    def definitions(entries : Array({Node, Array(Node)})) : Node
      list = Node.new(:definitions)
      entries.each do |(term, blocks)|
        adopt(list, [adopt(Node.new(:term), [term]), adopt(Node.new(:description), blocks)])
      end
      list
    end

    def table(columns : Int32, header : Bool, rows : Array(Array(DocUtil::Cell(Node)))) : Node
      table = Node.new(:table)
      table.header = header
      table.aligns = Array.new(columns) { DocUtil::Align::Start }
      taken = Array.new(rows.size) { Array.new(columns, false) }
      grid = Array.new(rows.size) { Array.new(columns) { [] of DocUtil::Span } }
      rows.each_with_index do |row, r|
        col = 0
        row.each do |cell|
          while col < columns && taken[r][col]
            col += 1
          end
          break if col >= columns
          grid[r][col] = Markdown.spans_of(cell.node)
          table.aligns[col] = cell.align if r == 0 || !header
          (r...Math.min(r + cell.rowspan, rows.size)).each do |rr|
            (col...Math.min(col + cell.colspan, columns)).each { |cc| taken[rr][cc] = true }
          end
          col += cell.colspan
        end
      end
      grid.each { |cells| table.rows << cells }
      table
    end

    # Shows a manual page's name and section as its title.
    def meta(entries : Array({String, String})) : Node?
      values = entries.to_h
      title = values["title"]? || return nil
      section = values["section"]?
      heading(1, [DocUtil::Span.new(section ? "#{title}(#{section})" : title)])
    end

    def fields(entries : Array({Node, Array(Node)}), kind : DocUtil::RestructuredText::FieldKind) : Node
      definitions(entries)
    end

    # Adds *children* to *parent*, splicing in the children of columns.
    private def adopt(parent : Node, children : Array(Node)) : Node
      children.each do |child|
        if child.kind.column?
          child.children.first?.try { |first| first.line ||= child.line }
          adopt(parent, child.children)
        else
          child.parent = parent
          parent.children << child
        end
      end
      parent
    end
  end

  # :nodoc:
  class RestructuredTextBuilder < DocUtil::RestructuredText::Builder(Node)
    include BlockNodes

    # Shows the code directives of reStructuredText and Sphinx as code blocks.
    def directive(d : DocUtil::RestructuredText::Directive(Node)) : Node?
      return super unless d.name.in?("code", "code-block", "sourcecode")
      lines = d.content.dup
      while lines.first?.try(&.blank?)
        lines.shift
      end
      while lines.last?.try(&.blank?)
        lines.pop
      end
      code(lines.join('\n'), d.arguments.split.first? || "")
    end
  end

  # :nodoc:
  class ManBuilder < DocUtil::Man::Builder(Node)
    include BlockNodes
  end

  # :nodoc:
  class AsciiDocBuilder < DocUtil::AsciiDoc::Builder(Node)
    include BlockNodes
  end

  # Returns the spans *node* shows, its blocks' spans joined by spaces.
  def self.spans_of(node : Node) : Array(DocUtil::Span)
    return node.spans if node.children.empty?
    node.children.each_with_object([] of DocUtil::Span) do |child, spans|
      inner = spans_of(child)
      next if inner.empty?
      spans << DocUtil::Span.new(" ") unless spans.empty?
      spans.concat(inner)
    end
  end

  # Returns the label of item *n* counted with *enumerator*.
  def self.enumerate(n : Int32, enumerator : DocUtil::Enumerator) : String
    case enumerator
    in .arabic?      then n.to_s
    in .lower_alpha? then alpha(n).downcase
    in .upper_alpha? then alpha(n)
    in .lower_roman? then roman(n).downcase
    in .upper_roman? then roman(n)
    end
  end

  private def self.alpha(n : Int32) : String
    label = ""
    while n > 0
      n -= 1
      label = ('A' + n % 26).to_s + label
      n //= 26
    end
    label
  end

  ROMAN = { {1000, "M"}, {900, "CM"}, {500, "D"}, {400, "CD"}, {100, "C"}, {90, "XC"},
           {50, "L"}, {40, "XL"}, {10, "X"}, {9, "IX"}, {5, "V"}, {4, "IV"}, {1, "I"} }

  private def self.roman(n : Int32) : String
    String.build do |io|
      ROMAN.each do |(value, digits)|
        while n >= value
          io << digits
          n -= value
        end
      end
    end
  end
end
