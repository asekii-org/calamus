module Calamus::Markdown
  # How a rendering lays out code lines wider than the room their block leaves them.
  enum CodeFit
    # Word-wrapped with the text around them, as glamour does.
    Flow
    # Cut at their room into rows that each keep the block's indent.
    Wrap
    # Kept whole on one row, wider than the rendering where they do not fit.
    Keep
  end

  # A line of a code block in a `Layout`: the indent before it, its highlighted code and the room it has.
  struct CodeLine
    # The row of the layout the line starts on.
    getter row : Int32
    # What the enclosing blocks draw before the code: margins, quote bars and the block's indent.
    getter prefix : String
    getter code : String
    # The columns between the prefix and the right edge of the rendering.
    getter room : Int32
    # One styled blank cell, repeated to fill the room after the code.
    getter pad : String
    getter prefix_width : Int32
    getter width : Int32

    def initialize(@row : Int32, @prefix : String, @code : String, room : Int32, @pad : String)
      @room = Math.max(room, 1)
      @prefix_width = Ansi.width(@prefix)
      @width = Ansi.width(@code)
    end

    # Returns the line as one row, the code whole.
    def whole : String
      @prefix + @code + filler(@width)
    end

    # Returns the line as rows of at most `#room` code columns, each led by the prefix.
    def wrapped : Array(String)
      return [whole] if @width <= @room
      (0...@width).step(@room).map do |left|
        piece = Ansi.cut(@code, left, left + @room)
        @prefix + piece + filler(Ansi.width(piece))
      end.to_a
    end

    # Returns the pad that fills the room after *used* code columns.
    def filler(used : Int32) : String
      used < @room ? @pad * (@room - used) : ""
    end
  end

  # The lines of one code block in a `Layout`, in order.
  struct CodeBlock
    getter lines : Array(CodeLine)

    def initialize(@lines : Array(CodeLine))
    end

    # Returns how far the code scrolls sideways before its widest line ends at the right edge.
    def max_x : Int32
      @lines.max_of? { |l| l.width - l.room }.try { |n| Math.max(n, 0) } || 0
    end
  end

  # A rendering with its code blocks located: the text, and each block's lines and rows in it.
  struct Layout
    getter text : String
    # The code blocks, empty for a `CodeFit::Flow` rendering.
    getter blocks : Array(CodeBlock)

    # Returns the row and the source line where each top-level block starts, in ascending order of both.
    getter anchors : Array({Int32, Int32})

    def initialize(@text : String, @blocks : Array(CodeBlock) = [] of CodeBlock,
                   @anchors : Array({Int32, Int32}) = [] of {Int32, Int32})
    end

    # Returns the source line shown at *row*, exact at the start of a block and estimated inside it. It can lie past the
    # end of the source.
    def line_at(row : Int32) : Int32
      translate(row, 0, 1)
    end

    # Returns the row that shows the source *line*, exact at the start of a block and estimated inside it. It can lie
    # past the last row.
    def row_at(line : Int32) : Int32
      translate(line, 1, 0)
    end

    private def translate(value : Int32, from : Int32, to : Int32) : Int32
      index = @anchors.bsearch_index { |anchor, _| anchor[from] > value } || @anchors.size
      return @anchors.first?.try { |anchor| Math.min(value, anchor[to]) } || value if index == 0
      start = @anchors[index - 1]
      offset = value - start[from]
      return start[to] + offset unless stop = @anchors[index]?
      start[to] + (offset.to_i64 * (stop[to] - start[to]) // (stop[from] - start[from])).to_i
    end
  end
end
