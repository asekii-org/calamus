require "unicodeutil"
require "../tui"
require "../style"
require "./clipboard"
require "./cursor"

module Calamus::Widgets
  # A line of input behind a label, such as a search or a command line.
  class PromptInput
    property prompt : String = ""
    property prompt_style : Style = Style.new
    property width : Int32 = 80

    # The index of the cursor, in grapheme clusters.
    getter position : Int32 = 0

    @clusters = [] of String

    # Returns the cursor drawn in the text.
    getter cursor : Cursor

    def initialize(@cursor : Cursor = Cursor.new)
    end

    # Returns the terminal's cursor in the text, or `nil` when the cursor is drawn.
    def text_cursor : TUIUtil::TextCursor?
      widths = cluster_widths
      first, _ = window(widths)
      @cursor.at(UnicodeUtil::Cells.of(@prompt) + widths[first...@position].sum, 0, bar: true)
    end

    # Shows the cursor and returns its first blink tick.
    def focus : TUI::Cmd?
      @cursor.focus
    end

    # Returns the typed text.
    def value : String
      @clusters.join
    end

    # Replaces the text and moves to its end.
    def value=(text : String) : String
      @clusters = clusters(text)
      @position = @clusters.size
      text
    end

    # Handles a message and returns the command it starts, if any.
    def update(msg : TUI::Msg) : TUI::Cmd?
      case msg
      when TUI::KeyMsg   then press(msg.key)
      when TUI::PasteMsg then insert(msg.text)
      when ClipboardMsg  then insert(msg.text)
      else                    @cursor.update(msg)
      end
    end

    # Returns the label and as much of the text around the cursor as fits `#width`.
    def view : String
      widths = cluster_widths
      first, room = window(widths)
      last = Math.min(@position + 1, @clusters.size)
      while last < @clusters.size && widths[last] <= room
        room -= widths[last]
        last += 1
      end

      @cursor.char = @clusters[@position]? || " "
      String.build do |io|
        io << @prompt_style.inline.render(@prompt) unless @prompt.empty?
        (first...@position).each { |index| io << @clusters[index] }
        io << @cursor.view
        (@position + 1...last).each { |index| io << @clusters[index] }
      end
    end

    private def cluster_widths : Array(Int32)
      @clusters.map { |cluster| UnicodeUtil::Cells.of(cluster) }
    end

    # The first cluster shown, and the cells left after the cursor.
    private def window(widths : Array(Int32)) : {Int32, Int32}
      first = @position
      room = Math.max(@width, 1) - (widths[@position]? || 1)
      while first > 0 && widths[first - 1] <= room
        first -= 1
        room -= widths[first]
      end
      {first, room}
    end

    private def press(key : TUI::Key) : TUI::Cmd?
      case key.to_s
      when "left", "ctrl+b"      then move(@position - 1)
      when "right", "ctrl+f"     then move(@position + 1)
      when "home", "ctrl+a"      then move(0)
      when "end", "ctrl+e"       then move(@clusters.size)
      when "alt+left", "alt+b"   then move(word_start)
      when "alt+right", "alt+f"  then move(word_end)
      when "backspace", "ctrl+h" then delete(@position - 1, @position)
      when "delete", "ctrl+d"    then delete(@position, @position + 1)
      when "ctrl+w"              then delete(word_start, @position)
      when "ctrl+u"              then delete(0, @position)
      when "ctrl+k"              then delete(@position, @clusters.size)
      when "ctrl+v"              then Clipboard.paste_cmd
      else
        insert(key.text) unless key.ctrl? || key.alt? || key.text.empty?
      end
    end

    private def move(position : Int32) : TUI::Cmd?
      @position = position.clamp(0, @clusters.size)
      @cursor.reset_blink
    end

    private def delete(from : Int32, to : Int32) : TUI::Cmd?
      from = Math.max(from, 0)
      to = Math.min(to, @clusters.size)
      @clusters.delete_at(from, to - from) if to > from
      move(from)
    end

    # Joined again after the insertion, as a combining mark belongs to what precedes it.
    private def insert(text : String) : TUI::Cmd?
      before = clusters(@clusters[0...@position].join + line(text))
      @clusters = before + @clusters[@position..]
      move(before.size)
    end

    private def line(text : String) : String
      text.scrub.gsub(/\s*[\r\n]+\s*/, ' ').gsub('\t', ' ').delete(&.control?)
    end

    private def clusters(text : String) : Array(String)
      text.graphemes.map(&.to_s)
    end

    private def word_start : Int32
      index = @position
      while index > 0 && @clusters[index - 1].blank?
        index -= 1
      end
      while index > 0 && !@clusters[index - 1].blank?
        index -= 1
      end
      index
    end

    private def word_end : Int32
      index = @position
      while index < @clusters.size && @clusters[index].blank?
        index += 1
      end
      while index < @clusters.size && !@clusters[index].blank?
        index += 1
      end
      index
    end
  end
end
