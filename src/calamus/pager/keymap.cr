require "texteditutil/keys"

module Calamus::Pager
  # What the pager does on a key besides running a calamus action.
  enum Command
    Quit
    Abort
    Help
    Wrap
    Raw
    CodeMode
    Yank
    PageDown
    PageUp
    HalfDown
    HalfUp
    LineDown
    LineUp
    # Waits for the key of an `TextEditUtil::Keys::VIEW` motion.
    View
    # Opens the prompt for a pager command such as `wrap` or `code box`.
    Prompt
  end

  # What a key of the pager does.
  alias Effect = TextEditUtil::Keys::Act | TextEditUtil::Keys::CharAct | TextEditUtil::Keys::Ask | Command
  # A key of the pager.
  alias Entry = TextEditUtil::Keys::Entry(Command)

  # The pager's keys by help pane section, Kakoune's normal mode on a buffer that cannot change.
  SECTIONS = [
    {"Move", TextEditUtil::Keys.moves(Command)},
    {"Select", TextEditUtil::Keys.selects(Command) + [
      Entry.new(%w(y), "y", "copy to the clipboard", Command::Yank),
    ]},
    {"Search", TextEditUtil::Keys.searches(Command)},
    {"View", [
      Entry.new(%w(pgdown ctrl+f), "pgdn ctrl+f", "page down", Command::PageDown),
      Entry.new(%w(pgup ctrl+b), "pgup ctrl+b", "page up", Command::PageUp),
      Entry.new(%w(ctrl+d), "ctrl+d ctrl+u", "half page", Command::HalfDown),
      Entry.new(%w(ctrl+u), "", "", Command::HalfUp),
      Entry.new(%w(ctrl+e), "ctrl+e ctrl+y", "one line", Command::LineDown),
      Entry.new(%w(ctrl+y), "", "", Command::LineUp),
      Entry.new(%w(v), "v ‹ctbjkhl›", "center, top, bottom, scroll", Command::View),
      Entry.new(%w(ctrl+w), "ctrl+w", "wrap", Command::Wrap),
      Entry.new(%w(alt+r), "alt+r", "rendered / raw", Command::Raw),
      Entry.new(%w(alt+c), "alt+c", "code blocks", Command::CodeMode),
      Entry.new(%w(:), ":", "command: wrap, raw, code ‹mode›, help, q", Command::Prompt),
      Entry.new(%w(f1), "f1", "this help", Command::Help),
      Entry.new(%w(q esc), "q esc", "quit", Command::Quit),
      Entry.new(%w(ctrl+c), "ctrl+c", "abort", Command::Abort),
    ]},
  ]

  # Each key name with what it does.
  KEYS = SECTIONS.each_with_object({} of String => Effect) do |(_, entries), keys|
    entries.each { |entry| entry.keys.each { |key| keys[key] ||= entry.effect } }
  end
end
