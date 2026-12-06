module Calamus
  class Syntax
    @indenters = {} of {SyntaxLayer, Int32, Int32} => Indenter

    # Returns the indentation the indents queries give *line*, as a display
    # width, or `nil` when they keep its indentation or no layer at *line*
    # has an indents query.
    #
    # *width* is the display width of one indentation level. The deepest
    # layer with an indents query at the line's first non-blank character
    # decides, by the rules of its query's convention: nvim-treesitter's
    # `@indent.*` captures (and their legacy names), or Helix's `@indent`,
    # `@outdent`, `@align`, `@anchor` and `@extend` captures.
    def indent(line : LineCount | Int, *, width : Int = 4, tabstop : Int = 8) : Int32?
      row = line.to_i
      return unless 0 <= row < @buffer.line_count.to_i
      position = Coord.new(row, Indenter.first_non_blank(@buffer[row]))
      previous = row - 1
      while previous > 0 && Indenter.blank?(@buffer[previous])
        previous -= 1
      end
      needed = Math.max(previous, 0)..row
      layers(position).each do |layer|
        query = layer.language.query(:indents) || next
        key = {layer, width.to_i32, tabstop.to_i32}
        indenter = @indenters[key]?
        unless indenter && indenter.covers?(needed)
          indenter = @indenters[key] = Indenter.for(@buffer, layer, query, Math.max(width.to_i32, 1), tabstop.to_i32,
            Indenter.window(layer, needed))
        end
        return indenter.indent(row)
      end
    end

    private abstract class Indenter
      def self.for(buffer : Buffer, layer : SyntaxLayer, query : LanguageQuery, width : Int32, tabstop : Int32,
                   lines : Range(Int32, Int32)) : Indenter
        if query.convention.helix?
          HelixIndenter.new(buffer, layer, query, width, tabstop, lines)
        else
          NvimIndenter.new(buffer, layer, query, width, tabstop, lines)
        end
      end

      # Returns the lines of the children of *layer*'s root that overlap
      # *needed*, or *needed* when none do.
      #
      # The indentation of a row reads captures of the nodes on that row,
      # on the previous non-blank one and their ancestors: all of them
      # overlap *needed*, so a query limited to the returned lines finds
      # them, and whole top-level nodes let one query serve their rows.
      def self.window(layer : SyntaxLayer, needed : Range(Int32, Int32)) : Range(Int32, Int32)
        first = needed.begin
        last = needed.end
        layer.tree.root.children.each do |child|
          child_first = child.begin.line.to_i
          child_last = child.end.column.zero? && child.end.line > child.begin.line ? child.end.line.to_i - 1 : child.end.line.to_i
          next if child_last < needed.begin
          break if child_first > needed.end
          first = Math.min(first, child_first)
          last = Math.max(last, child_last)
        end
        first..last
      end

      # Returns whether *text* holds only spaces and tabs before its end of
      # line.
      def self.blank?(text : String) : Bool
        first = first_non_blank(text)
        first >= text.bytesize || text.byte_at(first) === '\n'
      end

      # Returns the byte offset of the first character of *text* that is
      # not a space or a tab.
      def self.first_non_blank(text : String) : Int32
        index = 0
        while index < text.bytesize && (text.byte_at(index) === ' ' || text.byte_at(index) === '\t')
          index += 1
        end
        index
      end

      def initialize(@buffer : Buffer, @layer : SyntaxLayer, @query : LanguageQuery, @width : Int32,
                     @tabstop : Int32, @lines : Range(Int32, Int32))
      end

      abstract def indent(row : Int32) : Int32?

      # Returns whether the captures read cover the rows *needed* reads.
      def covers?(needed : Range(Int32, Int32)) : Bool
        @lines.begin <= needed.begin && needed.end <= @lines.end
      end

      protected def first_non_blank(row : Int32) : Int32
        Indenter.first_non_blank(@buffer[row])
      end

      protected def blank?(row : Int32) : Bool
        Indenter.blank?(@buffer[row])
      end

      # Returns the display width of the indentation of *row*.
      protected def indentation(row : Int32) : Int32
        @buffer.column(Coord.new(row, first_non_blank(row)), @tabstop).to_i
      end

      protected def node_at(row : Int32, column : Int32) : SyntaxNode?
        @layer.tree.node(Coord.new(row, column))
      end
    end

    # nvim-treesitter's `indent.lua`.
    private class NvimIndenter < Indenter
      @captures = {} of String => Hash(SyntaxNode, Int32)

      def initialize(buffer : Buffer, layer : SyntaxLayer, query : LanguageQuery, width : Int32, tabstop : Int32,
                     lines : Range(Int32, Int32))
        super
        query.each_match(layer.tree.root, lines) do |match|
          match.captures.each do |capture|
            (@captures[capture.name] ||= {} of SyntaxNode => Int32)[capture.node] = match.pattern
          end
        end
      end

      def indent(row : Int32) : Int32?
        node = blank?(row) ? blank_line_node(row) : node_at(row, first_non_blank(row))
        return 0 unless node
        return 0 if pattern("indent.zero", node)
        root = @layer.tree.root
        indent = root.begin == Coord.new(0, 0) ? 0 : indentation(root.begin.line.to_i)
        processed = Set(Int32).new
        current = node
        while current
          begin_pattern = pattern("indent.begin", current)
          align_pattern = pattern("indent.align", current)
          srow = current.begin.line.to_i
          erow = current.end.line.to_i
          spans = srow < row && row <= erow
          return if begin_pattern.nil? && align_pattern.nil? && spans && pattern("indent.auto", current)
          return 0 if begin_pattern.nil? && spans && pattern("indent.ignore", current)

          done = false
          should_process = !processed.includes?(srow)
          if should_process && ((pattern("indent.branch", current) && srow == row) ||
             (pattern("indent.dedent", current) && srow != row))
            indent -= @width
            done = true
          end
          in_error = should_process && current.parent.try(&.has_error?) == true
          if should_process && begin_pattern &&
             (srow != erow || in_error || @query.property?(begin_pattern, "indent.immediate")) &&
             (srow != row || @query.property?(begin_pattern, "indent.start_at_same_line"))
            indent += @width
            done = true
          end
          if in_error && align_pattern.nil?
            current.children.each do |child|
              break if align_pattern = pattern("indent.align", child)
            end
          end
          if should_process && align_pattern && (srow != erow || in_error) && srow != row
            open, open_last = delimiter(current, align_pattern, "indent.open_delimiter", 0)
            close, close_last = delimiter(current, align_pattern, "indent.close_delimiter", 1)
            if open
              open_row = open.begin.line.to_i
              close_row = close.try(&.begin.line.to_i)
              absolute = false
              if open_last
                indent += @width
                indent = Math.max(indent - @width, 0) if close_last && close_row && close_row < row
              elsif close_last && close_row && open_row != close_row && close_row < row
                indent = Math.max(indent - @width, 0)
              else
                increment = @query.property(align_pattern, "indent.increment").try(&.to_i?) || 1
                indent = @buffer.column(open.begin, @tabstop).to_i + increment
                absolute = true
              end
              if close_row && close_row != open_row && close_row == row &&
                 @query.property?(align_pattern, "indent.avoid_last_matching_next") &&
                 indent <= indentation(open_row) + @width
                indent += @width
              end
              done = true
              return indent if absolute
            end
          end
          processed << srow if done
          current = current.parent
        end
        indent
      end

      private def pattern(name : String, node : SyntaxNode) : Int32?
        @captures[name]?.try(&.[node]?)
      end

      # Returns the node that decides the indentation of blank *row*: the
      # last one on the previous non-blank line, before a trailing comment.
      private def blank_line_node(row : Int32) : SyntaxNode?
        previous = row - 1
        while previous >= 0 && blank?(previous)
          previous -= 1
        end
        return node_at(row, first_non_blank(row)) if previous < 0
        text = @buffer[previous]
        node = node_at(previous, last_non_blank(text)) || return
        if node.type.includes?("comment")
          first = node_at(previous, first_non_blank(previous))
          if first && first != node
            before = text.byte_slice(0, node.begin.column.to_i)
            node = node_at(previous, last_non_blank(before)) || node unless before.blank?
          end
        end
        node = node_at(row, first_non_blank(row)) if pattern("indent.end", node)
        node
      end

      # Returns the byte offset of the last non-blank character of *text*.
      private def last_non_blank(text : String) : Int32
        stripped = text.rstrip
        return 0 if stripped.empty?
        stripped.bytesize - stripped[-1].bytesize
      end

      # Returns the child of *node* that `#set! key` names (or the legacy
      # two-character `delimiter`'s *index*-th character), and whether only
      # blanks and delimiter characters follow it on its line; *node* itself
      # when the pattern names no delimiter.
      private def delimiter(node : SyntaxNode, pattern : Int32, key : String, index : Int32) : {SyntaxNode?, Bool}
        type = @query.property(pattern, key) || @query.property(pattern, "delimiter").try(&.[index]?.try(&.to_s))
        return {node, false} unless type
        node.children.each do |child|
          next unless child.type == type
          rest = @buffer[child.end.line].byte_slice(child.end.column.to_i)
          return {child, rest.each_char.all? { |char| char.whitespace? || type.includes?(char) }}
        end
        {nil, false}
      end
    end

    # Helix's `treesitter_indent_for_pos`.
    private class HelixIndenter < Indenter
      private enum Kind
        Indent
        IndentAlways
        Outdent
        OutdentAlways
        Align
      end

      private record Capture, kind : Kind, all : Bool, align : Int32

      # The indentation added by one line: Helix's `Indentation`.
      private struct Level
        @indent = 0
        @indent_always = 0
        @outdent = 0
        @outdent_always = 0
        @align : Int32? = nil

        getter indent, indent_always, outdent, outdent_always, align

        def add_capture(capture : Capture) : Nil
          case capture.kind
          in .indent?
            @indent = 1 if @indent_always == 0
          in .indent_always?
            @indent_always += 1
            @indent = 0
          in .outdent?
            @outdent = 1 if @outdent_always == 0
          in .outdent_always?
            @outdent_always += 1
            @outdent = 0
          in .align?
            @align ||= capture.align
          end
        end

        def add_line(other : Level) : Nil
          return if @align
          @align = other.align
          @indent += other.indent
          @indent_always += other.indent_always
          @outdent += other.outdent
          @outdent_always += other.outdent_always
        end

        def width(unit : Int32) : Int32
          levels = Math.max(@indent + @indent_always - @outdent - @outdent_always, 0)
          (@align || 0) + levels * unit
        end
      end

      @indents = {} of SyntaxNode => Array(Capture)
      @extends = {} of SyntaxNode => Array(Bool)

      def initialize(buffer : Buffer, layer : SyntaxLayer, query : LanguageQuery, width : Int32, tabstop : Int32,
                     lines : Range(Int32, Int32))
        super
        query.each_match(layer.tree.root, lines) do |match|
          anchor = nil
          added = [] of {SyntaxNode, Kind, Bool}
          match.captures.each do |capture|
            kind = case capture.name
                   when "indent"         then Kind::Indent
                   when "indent.always"  then Kind::IndentAlways
                   when "outdent"        then Kind::Outdent
                   when "outdent.always" then Kind::OutdentAlways
                   when "align"          then Kind::Align
                   when "anchor"
                     anchor ||= capture.node
                     next
                   when "extend", "extend.prevent-once"
                     (@extends[capture.node] ||= [] of Bool) << (capture.name == "extend")
                     next
                   else
                     next
                   end
            scope = query.property(match.pattern, "scope")
            added << {capture.node, kind, scope ? scope == "all" : !(kind.indent? || kind.indent_always?)}
          end
          added.each do |node, kind, all|
            align = 0
            if kind.align?
              found = anchor || next
              align = @buffer.column(found.begin, @tabstop).to_i
            end
            (@indents[node] ||= [] of Capture) << Capture.new(kind, all, align)
          end
        end
      end

      def indent(row : Int32) : Int32?
        position = Coord.new(row, first_non_blank(row))
        node = node_at(row, position.column.to_i) || return
        if preceding = deepest_preceding(node, position)
          node = extended(node, preceding, row)
        end
        first_in_line = first_in_line(node)
        result = Level.new
        line = Level.new
        below = Level.new
        current = node
        loop do
          first = first_in_line.pop
          @indents[current]?.try &.each do |capture|
            if capture.all && first
              line.add_capture(capture)
            else
              below.add_capture(capture)
            end
          end
          parent = current.parent
          unless parent
            result.add_line(below) if current.begin.line.to_i < row
            result.add_line(line)
            break
          end
          node_row = current.begin.line.to_i
          parent_row = parent.begin.line.to_i
          if node_row != parent_row
            result.add_line(below) if node_row < row
            if node_row == parent_row + 1
              below = line
            else
              result.add_line(line)
              below = Level.new
            end
            line = Level.new
          end
          current = parent
        end
        result.width(@width)
      end

      # Returns the deepest last descendant of the last child of *node* that
      # ends before *position*.
      private def deepest_preceding(node : SyntaxNode, position : Coord) : SyntaxNode?
        preceding = node.children.reverse_each.find { |child| child.end <= position }
        while preceding && preceding.child_count > 0
          preceding = preceding.child(preceding.child_count - 1)
        end
        preceding
      end

      # Returns the innermost node from *preceding* up to *node* (not
      # included) whose `@extend` reaches *row*, or *node*. An
      # `@extend.prevent-once` skips the next `@extend` above it.
      private def extended(node : SyntaxNode, preceding : SyntaxNode, row : Int32) : SyntaxNode
        prevented = false
        current = preceding
        while current && current != node
          if flags = @extends[current]?
            if flags.includes?(true)
              if prevented
                prevented = false
              elsif current.end.line.to_i == row ||
                    indentation(row) // @width > indentation(current.begin.line.to_i) // @width
                return current
              end
            end
            prevented = true if flags.includes?(false)
          end
          current = current.parent
        end
        node
      end

      # Returns for *node* and each of its ancestors, root first, whether it
      # is the first node on its line.
      private def first_in_line(node : SyntaxNode) : Array(Bool)
        flags = [] of Bool?
        current = node
        while current
          previous = current.previous_sibling
          flags << previous.try(&.end.line.!=(current.begin.line))
          current = current.parent
        end
        parent_first = true
        flags.reverse.map do |flag|
          next parent_first if flag.nil?
          parent_first = flag
        end
      end
    end
  end

  module Actions
    # Sets the indentation of the lines of each selection to the one
    # `Syntax#indent` gives them, with `Options::INDENTWIDTH` and
    # `Options::TABSTOP`; lines it leaves alone keep theirs. vim `=`.
    #
    # Lines without non-blank characters stay as they are unless
    # *empty_lines*. The buffer is parsed again after each changed line.
    record IndentByTree < Action, empty_lines : Bool = false do
      def call(view : View) : Nil
        syntax_of(view)
        buffer = view.buffer
        tabstop = view[Options::TABSTOP]
        width = view[Options::INDENTWIDTH]
        rows = [] of Int32
        view.selections.each { |sel| (sel.min.line.to_i..sel.max.line.to_i).each { |row| rows << row } }
        rows.uniq!.sort!
        rows.each do |row|
          syntax = buffer.syntax || break
          text = buffer[row]
          blanks = ToggleComment.first_non_blank(text)
          next if !@empty_lines && (blanks >= text.bytesize || text.byte_at(blanks) === '\n')
          wanted = syntax.indent(row, width: width > 0 ? width : tabstop, tabstop: tabstop) || next
          whitespace = width > 0 ? " " * wanted : "\t" * (wanted // tabstop) + " " * (wanted % tabstop)
          next if text.byte_slice(0, blanks) == whitespace
          if blanks == 0
            buffer.insert(Coord.new(row, 0), whitespace)
          else
            buffer.replace(Coord.new(row, 0)...Coord.new(row, blanks), whitespace)
          end
        end
      end
    end
  end
end
