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
end
