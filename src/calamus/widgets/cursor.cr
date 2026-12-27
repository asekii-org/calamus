require "../tui"
require "../style"

module Calamus::Widgets
  # The drawn cursor of text inputs: blinks, stays or is hidden.
  class Cursor
    enum Mode
      Blink
      Static
      Hide

      # Returns the mode named by `--cursor.mode` (`blink`, `static`, `hide`).
      def self.named(name : String) : Mode
        parse?(name) || Blink
      end
    end

    BLINK_SPEED = 530.milliseconds

    # The tick toggling a cursor's blink state.
    class BlinkMsg < TUI::Msg
      getter id : UInt64
      getter tag : Int32

      def initialize(@id : UInt64, @tag : Int32)
      end
    end

    @@next_id = 0_u64

    getter mode : Mode
    property style : Style = Style.new
    property text_style : Style = Style.new
    property char : String = " "

    @id : UInt64
    @tag = 0
    @blinked = true
    @focus = false

    def initialize(@mode : Mode = Mode::Blink)
      @@next_id += 1
      @id = @@next_id
    end

    # Shows the cursor and starts blinking; returns the first blink tick.
    def focus : TUI::Cmd?
      @focus = true
      @blinked = @mode.hide?
      blink
    end

    def blur : Nil
      @focus = false
      @blinked = true
    end

    def mode=(mode : Mode) : Nil
      @mode = mode
      @blinked = mode.hide? || !@focus
    end

    # Shows the cursor again after it moved and restarts the blink timer.
    def reset_blink : TUI::Cmd?
      return nil unless @mode.blink? && @focus
      @blinked = false
      blink
    end

    def update(msg : TUI::Msg) : TUI::Cmd?
      return nil unless msg.is_a?(BlinkMsg) && msg.id == @id && msg.tag == @tag
      return nil unless @mode.blink? && @focus
      @blinked = !@blinked
      blink
    end

    def view : String
      return @text_style.inline.render(@char) if @blinked
      @style.inline.reverse.render(@char)
    end

    private def blink : TUI::Cmd?
      return nil unless @mode.blink? && @focus
      @tag += 1
      id, tag = @id, @tag
      TUI.tick(BLINK_SPEED) { BlinkMsg.new(id, tag).as(TUI::Msg?) }
    end
  end
end
