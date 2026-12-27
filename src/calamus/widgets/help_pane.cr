module Calamus
  # Pane listing key bindings in columns, drawn over a full-screen view.
  # :nodoc:
  class HelpPane
    # A title and its rows of keys and descriptions.
    alias Section = {String, Array({String, String})}

    CLOSE = Widgets::Binding.new(%w(f1 q esc), "f1", "close")
    DOWN  = Widgets::Binding.new(%w(j down ctrl+e), "j", "down")
    UP    = Widgets::Binding.new(%w(k up ctrl+y), "k", "up")
    PAGE  = Widgets::Binding.new(%w(pgdown ctrl+d ctrl+f space), "pgdn", "page down")
    BACK  = Widgets::Binding.new(%w(pgup ctrl+u ctrl+b), "pgup", "page up")

    getter? open = false

    @top = 0

    def open : Nil
      @open = true
      @top = 0
    end

    # Handles a key press while the pane is open. *height* is that of the
    # screen. Keys without a meaning here are swallowed.
    def update(msg : TUI::KeyMsg, height : Int32) : Nil
      page = Math.max(height // 2, 1)
      case msg
      when CLOSE then @open = false
      when DOWN  then @top += 1
      when UP    then @top -= 1
      when PAGE  then @top += page
      when BACK  then @top -= page
      end
    end

    # Returns *base* with the pane over it. *wide* sections go below the
    # columns, over the full width.
    def view(base : String, sections : Array(Section), wide : Array(Section), width : Int32, height : Int32) : String
      TUIUtil.overlay(base, render(sections, wide, width, height), width, height)
    end

    private def render(sections : Array(Section), wide : Array(Section), width : Int32, height : Int32) : String
      frame = Style.new.border(Border::ROUNDED).border_foreground("212").padding(0, 2)
      lines = columns(sections.map { |section| rows(section) }, width - frame.horizontal_frame_size)
      wide.each { |section| lines << "" << rows(section).join('\n') }
      lines = lines.flat_map(&.split('\n'))

      room = Math.max(height - 1 - frame.vertical_frame_size, 1)
      @top = @top.clamp(0, Math.max(lines.size - room, 0))
      # Every row takes the width of the widest, so the frame keeps its size
      # while scrolling.
      widest = lines.max_of { |line| Ansi.width(line) }
      shown = lines[@top, room]
      shown[-1] = Style.new.faint.render("↓ j/k scroll") if @top + room < lines.size
      frame.render(shown.join('\n') { |line| line + " " * Math.max(widest - Ansi.width(line), 0) })
    end

    private def columns(sections : Array(Array(String)), width : Int32) : Array(String)
      widest = sections.max_of { |rows| rows.max_of { |row| Ansi.width(row) } }
      count = ((width + 3) // (widest + 3)).clamp(1, sections.size)
      total = sections.sum(&.size) + sections.size - 1

      columns = [[] of String]
      sections.each do |rows|
        column = columns.last
        if !column.empty? && columns.size < count && column.size + rows.size > total // count
          columns << (column = [] of String)
        end
        column << "" unless column.empty?
        column.concat(rows)
      end
      TUIUtil.side_by_side(columns).split('\n')
    end

    private def rows(section : Section) : Array(String)
      title, keys = section
      key_style = Style.new.foreground("212")
      text_style = Style.new.foreground("250")
      width = keys.max_of? { |label, _| Ansi.width(label) } || 0
      [Style.new.bold.render(title)] + keys.map do |label, help|
        key_style.render(label + " " * (width - Ansi.width(label))) + "  " + text_style.render(help)
      end
    end
  end
end
