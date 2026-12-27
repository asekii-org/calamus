module Calamus::Widgets
  # A set of keys triggering one action, with the text the help line shows for it.
  class Binding
    getter keys : Array(String)
    getter help_key : String
    getter help_desc : String
    property? enabled : Bool

    def initialize(@keys : Array(String), @help_key : String = "", @help_desc : String = "", @enabled : Bool = true)
    end

    # Returns whether *msg* is a key press of one of this binding's keys while it is enabled.
    def ===(msg : TUI::Msg) : Bool
      @enabled && msg.is_a?(TUI::KeyMsg) && msg.key.matches?(@keys)
    end

    # :ditto:
    def matches?(msg : TUI::Msg) : Bool
      self === msg
    end
  end

  # The one-line key help at the bottom of interactive commands.
  class Help
    KEY       = Style.new.foreground("#626262")
    DESC      = Style.new.foreground("#4A4A4A")
    SEPARATOR = Style.new.foreground("#3C3C3C")

    SHORT_SEPARATOR = " • "
    ELLIPSIS        = "…"

    # The available width; 0 means unlimited.
    property width : Int32 = 0

    # Returns the help line for *bindings*, cut with an ellipsis when wider than `#width`.
    def short_view(bindings : Enumerable(Binding)) : String
      return "" if bindings.empty?
      separator = SEPARATOR.inline.render(SHORT_SEPARATOR)
      total = 0
      String.build do |io|
        bindings.each do |b|
          next unless b.enabled?
          sep = total > 0 ? separator : ""
          item = sep + KEY.inline.render(b.help_key) + " " + DESC.inline.render(b.help_desc)
          w = Ansi.width(item)
          if @width > 0 && total + w > @width
            tail = " " + SEPARATOR.inline.render(ELLIPSIS)
            if total + Ansi.width(tail) < @width
              io << tail
              break
            end
          end
          total += w
          io << item
        end
      end
    end
  end
end
