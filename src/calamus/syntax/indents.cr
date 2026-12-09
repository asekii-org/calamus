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
      position = Coord.new(row, first_non_blank(@buffer[row]))
      previous = row - 1
      while previous > 0 && blank?(@buffer[previous])
        previous -= 1
      end
      needed = Math.max(previous, 0)..row
      layers(position).each do |layer|
        query = layer.language.query(:indents) || next
        key = {layer, width.to_i32, tabstop.to_i32}
        indenter = @indenters[key]?
        unless indenter && indenter.covers?(needed)
          rows = TreeSitter::Indents.window(layer.tree.tree.root, needed)
          indenter = @indenters[key] = Indenter.new(@buffer, layer, query, width.to_i32, tabstop.to_i32, rows)
        end
        return indenter.indent(row)
      end
    end

    # Returns whether *text* holds only spaces and tabs before its end of
    # line.
    private def blank?(text : String) : Bool
      first = first_non_blank(text)
      first >= text.bytesize || text.byte_at(first) === '\n'
    end

    # Returns the byte offset of the first character of *text* that is not
    # a space or a tab.
    private def first_non_blank(text : String) : Int32
      index = 0
      while index < text.bytesize && (text.byte_at(index) === ' ' || text.byte_at(index) === '\t')
        index += 1
      end
      index
    end

    # The indentation of the rows *rows* of one layer, with wide characters
    # measured as the buffer displays them.
    private class Indenter < TreeSitter::Indents
      def initialize(@buffer : Buffer, layer : SyntaxLayer, query : LanguageQuery, width : Int32, tabstop : Int32,
                     @rows : Range(Int32, Int32))
        tree = layer.tree
        convention = query.convention.helix? ? Convention::Helix : Convention::Nvim
        super(query.query.query, tree.tree.root, tree.source, tree.source.lines,
          convention: convention, width: width, tabstop: tabstop, rows: @rows)
      end

      # Returns whether the captures read cover the rows *needed* reads.
      def covers?(needed : Range(Int32, Int32)) : Bool
        @rows.begin <= needed.begin && needed.end <= @rows.end
      end

      def display_column(row : Int32, column : Int32) : Int32
        return super unless row < @buffer.line_count.to_i
        @buffer.column(Coord.new(row, column), tabstop).to_i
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
