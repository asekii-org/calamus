require "./spec_helper"
require "vtutil"
require "xpty"

private DOCUMENT = "# Title\n\nSome *styled* words.\n"

# The program running on a pseudo terminal, and the emulated screen it draws on.
private class Session
  getter process : Process
  getter terminal : VTUtil::Terminal

  def initialize(@pty : Xpty::Pty, command : String, args : Array(String), dir : String)
    @terminal = VTUtil::Terminal.new(80, 24)
    @emulator = VTUtil::Emulator.new(@terminal)
    @emulator.on_output { |bytes| @pty.write(bytes) }
    @pty.read_timeout = 50.milliseconds
    @process = @pty.spawn(command, args, env: {"TERM" => "xterm-256color", "XDG_CONFIG_HOME" => dir}, chdir: dir)
  end

  # Types *text*.
  def type(text : String) : Nil
    @pty.write(text.to_slice)
  end

  # Waits until the screen shows *text*.
  def wait_for(text : String) : Nil
    deadline = Time.instant + 4.seconds
    until screen.includes?(text)
      raise "no #{text.inspect} on screen:\n#{screen}" if Time.instant > deadline
      pump
    end
  end

  # Waits until the screen no longer shows *text*.
  def wait_without(text : String) : Nil
    deadline = Time.instant + 4.seconds
    while screen.includes?(text)
      raise "still #{text.inspect} on screen:\n#{screen}" if Time.instant > deadline
      pump
    end
  end

  # Leaves insert mode. An escape directly followed by a key would read as that
  # key with alt.
  def escape : Nil
    type("\e")
    wait_for("NORMAL")
  end

  # Waits until the block returns true.
  def wait_until(what : String, & : -> Bool) : Nil
    deadline = Time.instant + 4.seconds
    until yield
      raise "no #{what}:\n#{screen}" if Time.instant > deadline
      pump
    end
  end

  # Waits for the program to end and returns its exit code.
  def finish : Int32
    done = Channel(Int32).new(1)
    spawn { done.send(@process.wait.exit_code) }
    deadline = Time.instant + 4.seconds
    loop do
      select
      when code = done.receive
        return code
      when timeout(10.milliseconds)
        raise "still running:\n#{screen}" if Time.instant > deadline
        pump
      end
    end
  end

  def screen : String
    String.build { |io| @terminal.replay(io, alternate: true) }.gsub(/\e\][^\a\e]*(?:\a|\e\\)|\e\[[0-9;:?]*[ -\/]*[@-~]/, "")
  end

  private def pump : Nil
    buffer = Bytes.new(4096)
    count = @pty.read(buffer)
    @emulator.feed(String.new(buffer[0, count])) if count > 0
  rescue IO::Error
  end
end

private def with_session(command : String, args : Array(String), dir : String, &)
  Xpty.open(80, 24) do |pty|
    session = Session.new(pty, command, args, dir)
    begin
      yield session
    ensure
      session.process.terminate unless session.process.terminated?
    end
  end
end

private BINARY = File.tempname("calamus-bin")

describe "calamus in a terminal" do
  before_all do
    output = IO::Memory.new
    status = Process.run("crystal", ["build", "src/main.cr", "-o", BINARY], chdir: File.dirname(__DIR__), output: output, error: output)
    raise output.to_s unless status.success?
  end

  after_all { File.delete?(BINARY) }

  it "edits, renders and saves a file" do
    dir = File.tempname("calamus-terminal")
    Dir.mkdir(dir)
    path = File.join(dir, "note.md")
    File.write(path, DOCUMENT)
    with_session(BINARY, ["note.md"], dir) do |session|
      session.wait_for("*styled*")
      session.type("iNew ")
      session.wait_for("New # Title")
      session.escape
      session.type("u")
      session.wait_without("New # Title")
      session.type("\er")
      session.wait_for("Some styled words.")
      session.type("\er")
      session.wait_for("*styled*")
      session.type("iMore ")
      session.wait_for("More # Title")
      session.escape
      session.type("\u{13}")
      session.type("\u{11}")
      session.finish.should eq(0)
    end
    File.read(path).should eq("More #{DOCUMENT}")
  ensure
    path.try { |file| File.delete?(file) }
    dir.try { |folder| Dir.delete(folder) if Dir.exists?(folder) }
  end

  it "takes the light theme when the terminal turns light" do
    dir = File.tempname("calamus-terminal")
    Dir.mkdir(dir)
    path = File.join(dir, "note.md")
    File.write(path, "# Title\n\n## Middle\n")
    with_session(BINARY, ["-p", "note.md"], dir) do |session|
      session.wait_for("Middle")
      row = (0...24).find! { |y| session.terminal.row_text(y).includes?("Middle") }
      column = session.terminal.row_text(row).index!("Middle")
      color = -> { session.terminal.cell(column, row).fg }
      dark = color.call
      session.terminal.colors.foreground = "#000000"
      session.terminal.colors.background = "#ffffff"
      session.type("\e[?997;2n")
      session.wait_until("light theme") { color.call != dark }
      session.type("q")
      session.finish.should eq(0)
    end
  ensure
    path.try { |file| File.delete?(file) }
    dir.try { |folder| Dir.delete(folder) if Dir.exists?(folder) }
  end

  it "pages piped text with keys from the terminal" do
    dir = File.tempname("calamus-terminal")
    Dir.mkdir(dir)
    with_session("/bin/sh", ["-c", "printf '# Piped\\n\\nSome *styled* words.\\n\\n- one\\n- two\\n\\n[link](https://example.com)\\n' | #{BINARY}"], dir) do |session|
      session.wait_for("Some styled words.")
      session.type("q")
      session.finish.should eq(0)
    end
  ensure
    dir.try { |folder| Dir.delete(folder) if Dir.exists?(folder) }
  end
end
