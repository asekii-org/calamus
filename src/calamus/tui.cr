require "tuiutil"

# The terminal program types the widgets are built on.
module Calamus::TUI
  alias Msg = TUIUtil::Msg
  alias KeyMsg = TUIUtil::KeyMsg
  alias PasteMsg = TUIUtil::PasteMsg
  alias MouseMsg = TUIUtil::MouseMsg
  alias ResizeMsg = TUIUtil::ResizeMsg
  alias ExecMsg = TUIUtil::ExecMsg
  # :nodoc:
  alias CursorMsg = TUIUtil::CursorMsg
  # :nodoc:
  alias CursorLateMsg = TUIUtil::CursorLateMsg
  # :nodoc:
  alias QuitMsg = TUIUtil::QuitMsg
  # :nodoc:
  alias InterruptMsg = TUIUtil::InterruptMsg
  # :nodoc:
  alias TimeoutMsg = TUIUtil::TimeoutMsg
  # :nodoc:
  alias BatchMsg = TUIUtil::BatchMsg

  alias Cmd = TUIUtil::Cmd
  alias Model = TUIUtil::Model
  alias Host = TUIUtil::Host
  alias Key = TUIUtil::Key
  alias InputParser = TUIUtil::InputParser
  alias Renderer = TUIUtil::Renderer
  alias MouseLocator = TUIUtil::MouseLocator
  alias ClickCounter = TUIUtil::ClickCounter
  alias ClickTracker = TUIUtil::ClickTracker
  alias Regions = TUIUtil::Regions
  alias Press = TUIUtil::Press
  alias Hover = TUIUtil::Hover
  alias Drag = TUIUtil::Drag
  alias Focus = TUIUtil::Focus
  alias Selection = TUIUtil::Selection
  alias Scroll = TUIUtil::Scroll
  alias Typeahead = TUIUtil::Typeahead
  alias Keys = TUIUtil::Keys
  alias History = TUIUtil::History
  alias Program = TUIUtil::Program
  alias Aborted = TUIUtil::Aborted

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
