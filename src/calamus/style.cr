require "tuiutil/style"

# Edits and pages text in the terminal.
module Calamus
  # Raised when a theme, a configuration or a command line cannot be used.
  class Error < Exception
  end

  alias Ansi = TUIUtil::Ansi
  alias Border = TUIUtil::Border
  alias Color = TUIUtil::Color
  alias Pos = TUIUtil::Pos
  alias Position = TUIUtil::Position
  alias Style = TUIUtil::Style
  alias Table = TUIUtil::Table
  alias Term = TUIUtil::Term

  {% for name in %w[join_horizontal join_vertical overlay side_by_side place place_horizontal place_vertical style_ranges] %}
    # :nodoc:
    def self.{{name.id}}(*args, **options) : String
      TUIUtil.{{name.id}}(*args, **options)
    end
  {% end %}
end
