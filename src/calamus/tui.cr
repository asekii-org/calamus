require "tuiutil"

# The terminal program types the widgets are built on.
module Calamus::TUI
  include TUIUtil

  # Quits the program.
  QUIT = TUIUtil::QUIT

  # Aborts the program.
  INTERRUPT = TUIUtil::INTERRUPT

  # Returns a command that runs *cmds* at the same time, or nil when there are none.
  def self.batch(cmds : Enumerable(Cmd?)) : Cmd?
    TUIUtil.batch(cmds)
  end

  # :ditto:
  def self.batch(*cmds : Cmd?) : Cmd?
    TUIUtil.batch(cmds)
  end

  # Returns a command that sends the message *block* returns after *span*.
  def self.tick(span : Time::Span, &block : -> Msg?) : Cmd
    TUIUtil.tick(span, &block)
  end
end
