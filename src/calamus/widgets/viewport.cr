module Calamus::Widgets
  # Scrolls pre-rendered lines vertically and horizontally inside an optional frame style.
  class Viewport
    PAGE_DOWN      = Binding.new(%w(pgdown space f), "f/pgdn", "page down")
    PAGE_UP        = Binding.new(%w(pgup b), "b/pgup", "page up")
    HALF_PAGE_UP   = Binding.new(%w(u ctrl+u), "u", "½ page up")
    HALF_PAGE_DOWN = Binding.new(%w(d ctrl+d), "d", "½ page down")
    UP             = Binding.new(%w(up k), "↑/k", "up")
    DOWN           = Binding.new(%w(down j), "↓/j", "down")
    LEFT           = Binding.new(%w(left h), "←/h", "move left")
    RIGHT          = Binding.new(%w(right l), "→/l", "move right")

    getter height : Int32
    property width : Int32 = 0
    property style : Style = Style.new
    property horizontal_step : Int32 = 6
    # The lines one wheel notch scrolls.
    property wheel_delta : Int32 = 3
    getter lines : Array(String) = [] of String
    # Returns the prefix drawn before line *index* (counted from 0), fixed while the lines scroll sideways.
    property gutter : Proc(Int32, String)? = nil
    # The width of what `#gutter` returns.
    property gutter_width : Int32 = 0
    # Whether the lines scroll sideways.
    property? horizontal : Bool = true

    @longest = 0
    @scroll = TUI::Scroll.new

    def initialize(@height : Int32, @width : Int32 = 0)
    end

    def height=(h : Int32) : Nil
      @height = h
    end

    # The first line in view.
    def y_offset : Int32
      @scroll.offset
    end

    # The first column in view.
    def x_offset : Int32
      @scroll.column
    end

    # Replaces the content with *text*.
    def content=(text : String) : Nil
      lines = text.gsub("\r\n", "\n").split('\n')
      lines.clear if lines.size == 1 && Ansi.width(lines[0]) == 0
      @lines = lines
      @longest = lines.max_of? { |l| Ansi.width(l) } || 0
      sync_rows
    end

    def y_offset=(n : Int32) : Nil
      sync_rows
      @scroll.to(n)
    end

    # Scrolls as little as needed to bring line *index* into view.
    def show(index : Int32) : Nil
      sync_rows
      @scroll.show(index)
    end

    def x_offset=(n : Int32) : Nil
      sync_columns
      @scroll.to_column(n)
    end

    # The largest `#x_offset`: the longest line's end at the right edge.
    def max_x_offset : Int32
      return 0 unless @horizontal
      Math.max(0, @longest - columns_in_view)
    end

    # Scrolls to the start of the lines.
    def goto_line_start : Nil
      self.x_offset = 0
    end

    # Scrolls to the end of the longest line.
    def goto_line_end : Nil
      self.x_offset = max_x_offset
    end

    def max_y_offset : Int32
      Math.max(0, @lines.size - max_height)
    end

    # The number of content rows inside the frame.
    def max_height : Int32
      Math.max(0, @height - @style.vertical_frame_size)
    end

    # The number of content columns inside the frame.
    def max_width : Int32
      Math.max(0, @width - @style.horizontal_frame_size)
    end

    def at_top? : Bool
      y_offset <= 0
    end

    def at_bottom? : Bool
      y_offset >= max_y_offset
    end

    def scroll_down(n : Int32) : Nil
      sync_rows
      @scroll.by(n)
    end

    def scroll_up(n : Int32) : Nil
      scroll_down(-n)
    end

    def page_down : Nil
      scroll_down(@height)
    end

    def page_up : Nil
      scroll_up(@height)
    end

    def half_page_down : Nil
      scroll_down(@height // 2)
    end

    def half_page_up : Nil
      scroll_up(@height // 2)
    end

    def goto_top : Nil
      self.y_offset = 0
    end

    def goto_bottom : Nil
      self.y_offset = max_y_offset
    end

    # Scrolls on the default viewport keys and the mouse wheel: shift turns the wheel sideways.
    def update(msg : TUI::Msg) : Nil
      if msg.is_a?(TUI::MouseMsg)
        wheel(msg) unless msg.release?
        return
      end
      case msg
      when PAGE_DOWN      then page_down
      when PAGE_UP        then page_up
      when HALF_PAGE_DOWN then half_page_down
      when HALF_PAGE_UP   then half_page_up
      when DOWN           then scroll_down(1)
      when UP             then scroll_up(1)
      when LEFT           then scroll_right(-@horizontal_step)
      when RIGHT          then scroll_right(@horizontal_step)
      end
    end

    # Scrolls sideways by *n* columns, left when negative.
    def scroll_right(n : Int32) : Nil
      sync_columns
      @scroll.by_columns(n)
    end

    private def wheel(msg : TUI::MouseMsg) : Nil
      sync_rows
      sync_columns
      @scroll.step = @wheel_delta
      @scroll.column_step = @horizontal_step
      @scroll.handle(msg)
    end

    # The limits follow the style, gutter and size, which change between calls.
    private def sync_rows : Nil
      @scroll.height = max_height
      @scroll.size = @lines.size
    end

    private def sync_columns : Nil
      @scroll.width = columns_in_view
      @scroll.columns = @horizontal ? @longest : 0
    end

    private def columns_in_view : Int32
      Math.max(0, @gutter ? max_width - @gutter_width : @width)
    end

    # Returns the lines in view, cut to the width when any line is wider and led by the gutter; a width of 0 cuts
    # nothing.
    def visible_lines : Array(String)
      rows = max_height
      return [] of String if rows == 0
      top = Math.min(y_offset, @lines.size)
      lines = @lines[top, Math.min(rows, @lines.size - top)]
      if gutter = @gutter
        cols = Math.max(0, max_width - @gutter_width)
        return lines.map_with_index do |l, i|
          gutter.call(top + i) + (@width == 0 ? l : Ansi.cut(l, x_offset, x_offset + cols))
        end
      end
      return lines if @width == 0
      cols = max_width
      return [] of String if cols == 0
      return lines if x_offset == 0 && @longest <= cols
      lines.map { |l| Ansi.cut(l, x_offset, x_offset + cols) }
    end

    # Returns the visible lines joined, without padding or frame.
    def view : String
      visible_lines.join('\n')
    end

    # Returns the visible lines padded to the size inside the frame, then framed; empty without a size.
    def render : String
      w, h = @width, @height
      @style.width.try { |sw| w = Math.min(w, sw) unless sw == 0 }
      @style.height.try { |sh| h = Math.min(h, sh) unless sh == 0 }
      return "" if w == 0 || h == 0
      inner = Style.new.width(w - @style.horizontal_frame_size).height(h - @style.vertical_frame_size)
      @style.unset_width.unset_height.render(inner.render(visible_lines.join('\n')))
    end
  end
end
