require "base64"
require "../tui"

module Calamus::Widgets
  # Carries text read from the system clipboard.
  class ClipboardMsg < TUI::Msg
    getter text : String

    def initialize(@text : String)
    end
  end

  # Reads and writes the system clipboard through the platform's clipboard tool.
  module Clipboard
    WRITE_COMMANDS = [
      {"wl-copy", [] of String},
      {"xclip", ["-in", "-selection", "clipboard"]},
      {"xsel", ["--input", "--clipboard"]},
      {"pbcopy", [] of String},
    ]

    COMMANDS = [
      {"wl-paste", ["--no-newline"]},
      {"xclip", ["-out", "-selection", "clipboard"]},
      {"xsel", ["--output", "--clipboard"]},
      {"pbpaste", [] of String},
    ]

    # Clipboard tools run in command fibers; one at a time keeps a paste from reading before an earlier copy
    # or cut lands.
    @@lock = Mutex.new

    # Returns the clipboard text, or nil when no clipboard tool works.
    def self.read : String?
      @@lock.synchronize do
        COMMANDS.each do |cmd, args|
          next unless Process.find_executable(cmd)
          out_io = IO::Memory.new
          status = Process.run(cmd, args, output: out_io, error: Process::Redirect::Close)
          return out_io.to_s if status.success?
        end
        nil
      end
    end

    # Puts *text* on the clipboard and returns whether a clipboard tool took it.
    def self.write(text : String) : Bool
      @@lock.synchronize do
        WRITE_COMMANDS.each do |cmd, args|
          next unless Process.find_executable(cmd)
          status = Process.run(cmd, args, input: IO::Memory.new(text), output: Process::Redirect::Close,
            error: Process::Redirect::Close)
          return true if status.success?
        end
        false
      end
    end

    # Puts *text* on the clipboard with a clipboard tool, else asks the terminal to with OSC 52.
    def self.copy(text : String) : Nil
      return if write(text)
      # The terminal itself, which is not stderr when the host redirects it.
      File.open("/dev/tty", "w", &.print(osc52(text))) rescue nil
    end

    # Returns a command that puts *text* on the clipboard; see `.copy`.
    def self.copy_cmd(text : String) : TUI::Cmd
      -> { copy(text); nil.as(TUI::Msg?) }
    end

    # Returns a command that sends the clipboard's text as a `ClipboardMsg`; see `.read`.
    def self.paste_cmd : TUI::Cmd
      -> { read.try { |text| ClipboardMsg.new(text).as(TUI::Msg?) } }
    end

    # Returns the OSC 52 sequence that asks the terminal to put *text* on the clipboard, for when no clipboard
    # tool runs, as over SSH.
    def self.osc52(text : String) : String
      "\e]52;c;#{Base64.strict_encode(text)}\a"
    end
  end
end
