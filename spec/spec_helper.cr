require "spec"
require "tuiutil/spec"
require "../src/calamus/render"
require "../src/calamus/widgets/editor"
require "../src/calamus/pager"

FIXTURES = "#{__DIR__}/fixtures"

# Drives an interactive model the way the program loop does.
module Drive
  extend self

  NO_PADDING = {0, 0, 0, 0}

  # Returns the message of the key called *name* ("x", "enter", "ctrl+c").
  def key(name : String) : Calamus::TUI::KeyMsg
    return Calamus::TUI::KeyMsg.new(Calamus::TUI::Key.char(name[0])) if name.size == 1
    *mods, code = name.split('+')
    Calamus::TUI::KeyMsg.new(Calamus::TUI::Key.new(code, ctrl: mods.includes?("ctrl"), alt: mods.includes?("alt"), shift: mods.includes?("shift")))
  end

  # Presses keys by name and returns the last command.
  def press(model, *names : String) : Calamus::TUI::Cmd?
    names.map { |name| model.update(key(name)) }.last
  end

  def paste(model, text : String) : Calamus::TUI::Cmd?
    model.update(Calamus::TUI::PasteMsg.new(text))
  end

  def resize(model, width : Int32, height : Int32 = 24) : Calamus::TUI::Cmd?
    model.update(Calamus::TUI::ResizeMsg.new(width, height))
  end

  # Presses and releases the left button on a cell of the view, and returns the
  # command of the release.
  def click(model, x : Int32, y : Int32)
    model.update(Calamus::TUI::MouseMsg.new(:left, x, y))
    model.update(Calamus::TUI::MouseMsg.new(:left, x, y, release: true))
  end

  # Turns the wheel by *notches*, down when positive.
  def wheel(model, notches : Int32, x : Int32 = 0, y : Int32 = 0) : Nil
    button = notches < 0 ? Calamus::TUI::MouseMsg::Button::WheelUp : Calamus::TUI::MouseMsg::Button::WheelDown
    notches.abs.times { model.update(Calamus::TUI::MouseMsg.new(button, x, y)) }
  end

  # Sends raw terminal bytes read in one go, as when keys are typed ahead, and
  # stops at the first command that ends the program, as the program does.
  def type_ahead(model, bytes : String) : Calamus::TUI::Cmd?
    Calamus::TUI::InputParser.new.feed(bytes.to_slice, true).each do |msg|
      cmd = model.update(msg)
      return cmd if cmd == Calamus::TUI::QUIT || cmd == Calamus::TUI::INTERRUPT
    end
    nil
  end

  # Returns the lines of the view without styling or trailing blanks.
  def lines(model) : Array(String)
    Calamus::Ansi.strip(model.view).lines.map(&.rstrip)
  end

  def widest(model) : Int32
    lines(model).max_of? { |line| UnicodeUtil::Cells.of(line) } || 0
  end
end
