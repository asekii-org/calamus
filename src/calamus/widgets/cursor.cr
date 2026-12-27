require "../tui"
require "../style"

module Calamus::Widgets
  # The drawn cursor of text inputs: blinks, stays or is hidden.
  class Cursor
    alias Mode = TUIUtil::Blink::Mode

    property style : Style = Style.new
    property text_style : Style = Style.new
    property char : String = " "

    # Returns whether the terminal's own cursor marks the place, so none is drawn.
    property? terminal : Bool = false

    def initialize(mode : Mode = Mode::Blink, *, @terminal : Bool = false)
      @blink = TUIUtil::Blink.new(mode)
    end

    def mode : Mode
      @blink.mode
    end

    def mode=(mode : Mode) : Nil
      @blink.mode = mode
    end

    # Shows the cursor and starts blinking; returns the first blink tick.
    def focus : TUI::Cmd?
      @blink.focus
    end

    def blur : Nil
      @blink.blur
    end

    # Shows the cursor again after it moved and restarts the blink timer.
    def reset_blink : TUI::Cmd?
      @blink.reset
    end

    def update(msg : TUI::Msg) : TUI::Cmd?
      @blink.update(msg)
    end

    # Returns the terminal's cursor for a place *x* cells right and *y* lines
    # down, a bar with *bar* and else a block, or `nil` when `#terminal?` is
    # false or the cursor is hidden.
    def at(x : Int32, y : Int32, *, bar : Bool = false) : TUIUtil::TextCursor?
      return unless terminal?
      shape = case mode
              in .blink?  then bar ? TUIUtil::TextCursor::Shape::BlinkingBar : TUIUtil::TextCursor::Shape::BlinkingBlock
              in .static? then bar ? TUIUtil::TextCursor::Shape::Bar : TUIUtil::TextCursor::Shape::Block
              in .hide?   then return
              end
      TUIUtil::TextCursor.new(x, y, shape)
    end

    def view : String
      return @text_style.inline.render(@char) if terminal? || !@blink.visible?
      @style.inline.reverse.render(@char)
    end
  end
end
