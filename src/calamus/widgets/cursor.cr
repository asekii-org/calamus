require "../tui"
require "../style"

module Calamus::Widgets
  # The drawn cursor of text inputs: blinks, stays or is hidden.
  class Cursor
    alias Mode = TUIUtil::Blink::Mode

    property style : Style = Style.new
    property text_style : Style = Style.new
    property char : String = " "

    def initialize(mode : Mode = Mode::Blink)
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

    def view : String
      return @text_style.inline.render(@char) unless @blink.visible?
      @style.inline.reverse.render(@char)
    end
  end
end
