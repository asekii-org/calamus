require "./spec_helper"
require "../src/calamus"
require "../src/calamus/cli"

private DOCUMENT = "# Title\n\nFirst paragraph.\n\n## Middle\n\nSecond *paragraph*.\n\n## End\n\nLast words.\n"

private def with_file(content : String | Bytes, ext = ".md", &)
  dir = File.tempname("calamus-app")
  Dir.mkdir(dir)
  path = File.join(dir, "file#{ext}")
  File.write(path, content)
  yield path, dir
ensure
  if dir && Dir.exists?(dir)
    Dir.each_child(dir) { |name| File.delete(File.join(dir, name)) }
    Dir.delete(dir)
  end
end

private def app(dir : String, *paths, paging = false, width = 60, height = 20) : Calamus::App
  app = Calamus::App.new(Path[dir], paging: paging)
  paths.each { |path| app.open(path) }
  app.init
  Drive.resize(app, width, height)
  app
end

private def command(app, line : String) : Calamus::TUI::Cmd?
  Drive.press(app, ":")
  line.each_char { |char| Drive.press(app, char.to_s) }
  Drive.press(app, "enter")
end

private def type(app, text : String) : Nil
  text.each_char { |char| Drive.press(app, char.to_s) }
end

private def screen(app) : String
  Drive.lines(app).join('\n')
end

private def drop(app, x : Int32, y : Int32, mime : String, data : String) : Nil
  app.update(Calamus::TUI::DragMsg.new(:dropped, x, y, [mime]))
  app.update(Calamus::TUI::DropDataMsg.new(mime, data.to_slice))
end

# Returns what *cmd* writes to the terminal beside the screen.
private def status(cmd : Calamus::TUI::Cmd?) : String
  output = IO::Memory.new
  cmd.try(&.call).as?(TUIUtil::Status::Request).try(&.perform(TUIUtil::Status.new(output)))
  output.to_s
end

describe Calamus::App do
  it "names the shown buffer in the window title, once" do
    with_file(DOCUMENT) do |path, dir|
      File.write(File.join(dir, "other.txt"), "x\n")
      app = app(dir, path)
      status(Drive.press(app, "j")).should be_empty
      status(command(app, "e other.txt")).should contain("\e]2;other.txt - calamus\e\\")
      status(Drive.press(app, "j")).should be_empty
      status(command(app, "bn")).should contain("\e]2;file.md - calamus\e\\")
    end
  end

  it "quits with the plain command" do
    with_file(DOCUMENT) do |path, dir|
      Drive.press(app(dir, path), "ctrl+q").should eq(Calamus::TUI::QUIT)
    end
  end

  it "fills the screen exactly" do
    with_file(DOCUMENT) do |path, dir|
      app = app(dir, path)
      Drive.lines(app).size.should eq(20)
      Drive.press(app, "alt+r")
      Drive.lines(app).size.should eq(20)
      Drive.widest(app).should be <= 60
    end
  end

  it "keeps edits, undo and saving across both views" do
    with_file(DOCUMENT) do |path, dir|
      app = app(dir, path)
      Drive.press(app, "i")
      type(app, "Zebra")
      Drive.press(app, "esc")
      screen(app).should contain("Zebra# Title")
      Drive.press(app, "u")
      app.buffer.to_s.should eq(DOCUMENT)

      Drive.press(app, "i")
      type(app, "New ")
      Drive.press(app, "esc", "alt+r")
      app.rendered?.should be_true
      screen(app).should contain("New # Title")
      File.read(path).should eq(DOCUMENT)

      Drive.press(app, "alt+r")
      app.rendered?.should be_false
      Drive.press(app, "u")
      app.buffer.to_s.should eq(DOCUMENT)
      Drive.press(app, "U", "ctrl+s")
      File.read(path).should eq("New #{DOCUMENT}")
      app.buffer.modified?.should be_false
    end
  end

  it "renders edits made since the last toggle" do
    with_file(DOCUMENT) do |path, dir|
      app = app(dir, path)
      Drive.press(app, "alt+r", "alt+r", "i")
      type(app, "Early ")
      Drive.press(app, "esc", "alt+r")
      screen(app).should contain("Early")
    end
  end

  it "edits at the block the rendered view shows" do
    sections = (1..40).map { |n| "## Section #{n}\n\nText of part #{n}.\n" }.join('\n')
    with_file(sections) do |path, dir|
      app = app(dir, path, paging: true)
      app.rendered?.should be_true
      20.times { Drive.press(app, "j") }
      Drive.press(app, "ctrl+d")
      shown = screen(app).scan(/(?:Section|part) (\d+)/).map(&.[1].to_i)
      Drive.press(app, "i")
      app.rendered?.should be_false
      app.editor.inserting?.should be_true
      line = app.editor.session.selections.main.cursor.line.to_i
      (shown.min..shown.max).should contain(line // 4 + 1)
    end
  end

  it "saves every byte it did not edit" do
    { {"one\r\ntwo\r\n", "Xone\r\ntwo\r\n"},
     {Bytes[0x61, 0xff, 0x0a, 0xc3, 0x0a], Bytes[0x58, 0x61, 0xff, 0x0a, 0xc3, 0x0a]},
     {"no newline", "Xno newline"},
     {"\u{feff}bom\n", "\u{feff}Xbom\n"},
    }.each do |before, after|
      with_file(before, ".txt") do |path, dir|
        app = app(dir, path)
        Drive.press(app, "i", "X", "esc", "ctrl+s")
        File.open(path, &.getb_to_end).should eq(after.is_a?(String) ? after.to_slice : after)
      end
    end
  end

  it "asks about unsaved changes before leaving" do
    with_file("text\n", ".txt") do |path, dir|
      app = app(dir, path)
      Drive.press(app, "ctrl+q").should eq(Calamus::TUI::QUIT)

      app = app(dir, path)
      Drive.press(app, "i", "X", "esc")
      Drive.press(app, "ctrl+q").should be_nil
      Drive.press(app, "esc").should be_nil
      File.read(path).should eq("text\n")
      Drive.press(app, "ctrl+q")
      Drive.press(app, "s").should eq(Calamus::TUI::QUIT)
      File.read(path).should eq("Xtext\n")

      app = app(dir, path)
      Drive.press(app, "i", "Y", "esc", "ctrl+q")
      Drive.press(app, "d").should eq(Calamus::TUI::QUIT)
      File.read(path).should eq("Xtext\n")
    end
  end

  it "asks again about a buffer edited after its changes were discarded" do
    with_file("text\n", ".txt") do |path, dir|
      app = app(dir, path)
      app.open(File.join(dir, "other.txt"))
      Drive.press(app, "i", "X", "esc")
      app.open(path)
      Drive.press(app, "i", "Y", "esc", "ctrl+q")
      Drive.press(app, "d").should_not eq(Calamus::TUI::QUIT)
      Drive.press(app, "esc")
      Drive.press(app, "ctrl+q").should_not eq(Calamus::TUI::QUIT)
      Drive.press(app, "d").should_not eq(Calamus::TUI::QUIT)
      Drive.press(app, "d").should eq(Calamus::TUI::QUIT)
    end
  end

  it "asks before overwriting a file that changed on disk" do
    with_file("text\n", ".txt") do |path, dir|
      app = app(dir, path)
      Drive.press(app, "i", "X", "esc")
      File.write(path, "changed elsewhere\n")
      Drive.press(app, "ctrl+q")
      Drive.press(app, "s").should be_nil
      File.read(path).should eq("changed elsewhere\n")
      Drive.press(app, "o").should eq(Calamus::TUI::QUIT)
      File.read(path).should eq("Xtext\n")
    end
  end

  it "quits a paging session with q until something is edited" do
    with_file(DOCUMENT) do |path, dir|
      Drive.press(app(dir, path, paging: true), "q").should eq(Calamus::TUI::QUIT)
      app = app(dir, path, paging: true)
      Drive.press(app, "i", "X", "esc")
      Drive.press(app, "q").should_not eq(Calamus::TUI::QUIT)
      app.buffer.modified?.should be_true
    end
  end

  it "ends insert mode when it switches to the rendered view" do
    with_file(DOCUMENT) do |path, dir|
      app = app(dir, path)
      Drive.press(app, "i")
      type(app, "One ")
      Drive.press(app, "alt+r")
      app.editor.inserting?.should be_false
      Drive.press(app, "i")
      type(app, "Two ")
      app.buffer.to_s.should eq("One Two #{DOCUMENT}")
    end
  end

  it "finishes write-quit once a changed file is overwritten" do
    with_file(DOCUMENT) do |path, dir|
      app = app(dir, path)
      Drive.press(app, "i")
      type(app, "Mine ")
      Drive.press(app, "esc")
      File.write(path, "theirs, longer than before\n" * 20)
      command(app, "wq").should be_nil
      Drive.press(app, "esc")
      File.read(path).should start_with("theirs")
      Drive.press(app, "o").should_not eq(Calamus::TUI::QUIT)
      File.read(path).should start_with("theirs")
      Drive.press(app, "esc")
      Drive.press(app, "u")
      command(app, "wq").should be_nil
      Drive.press(app, "o").should eq(Calamus::TUI::QUIT)
      File.read(path).should eq("Mine #{DOCUMENT}")
    end
  end

  it "stays when write-quit cannot save" do
    with_file(DOCUMENT) do |_path, dir|
      app = app(dir)
      Drive.press(app, "i")
      type(app, "text")
      Drive.press(app, "esc")
      command(app, "wq").should be_nil
      screen(app).should contain("no file name")
    end
  end

  it "has no rendered view for code" do
    with_file("puts 1\n", ".rb") do |path, dir|
      app = app(dir, path)
      Drive.press(app, "alt+r")
      app.rendered?.should be_false
      screen(app).should contain("not a document")
    end
  end

  it "opens gzipped files read-only" do
    with_file("", ".md.gz") do |path, dir|
      File.open(path, "w") { |file| Compress::Gzip::Writer.open(file, &.print("# Hi\n")) }
      app = app(dir, path)
      app.buffer.read_only?.should be_true
      app.buffer.to_s.should eq("# Hi\n")
    end
  end

  describe "commands" do
    it "writes, opens and switches buffers" do
      with_file("one\n", ".txt") do |path, dir|
        app = app(dir, path)
        command(app, "e other.txt")
        Drive.press(app, "i", "Z", "esc")
        command(app, "w")
        File.read(File.join(dir, "other.txt")).should start_with("Z")
        command(app, "b file")
        app.buffer.to_s.should eq("one\n")
        command(app, "bn")
        app.buffer.to_s.should start_with("Z")
        command(app, "bd")
        app.buffer.to_s.should eq("one\n")
        command(app, "bd")
        Drive.lines(app).size.should eq(20)
        command(app, "wq")
      end
    end

    it "saves piped text under a name" do
      with_file("", ".txt") do |_path, dir|
        app = Calamus::App.new(Path[dir], paging: true)
        app.open_text("plain piped text\n")
        Drive.resize(app, 60, 20)
        command(app, "w saved.txt")
        File.read(File.join(dir, "saved.txt")).should eq("plain piped text\n")
      end
    end

    it "replaces files only with write!" do
      with_file(DOCUMENT) do |path, dir|
        other = File.join(dir, "other.md")
        File.write(other, "other")
        app = app(dir, path)
        command(app, "w other.md")
        File.read(other).should eq("other")
        command(app, "w! other.md")
        File.read(other).should eq(DOCUMENT)
        File.write(path, "changed elsewhere, and longer\n" * 20)
        command(app, "w!")
        File.read(path).should eq(DOCUMENT)
      end
    end

    it "keeps piped text bound to the name it was saved under" do
      with_file(DOCUMENT) do |_path, dir|
        app = Calamus::App.new(Path[dir], paging: true)
        app.open_text("plain\n")
        app.init
        Drive.resize(app, 60, 20)
        command(app, "w a  b.txt")
        File.read(File.join(dir, "a  b.txt")).should eq("plain\n")
        Drive.press(app, "i")
        type(app, "more ")
        Drive.press(app, "esc")
        command(app, "w")
        File.read(File.join(dir, "a  b.txt")).should eq("more plain\n")
        command(app, "q").should eq(Calamus::TUI::QUIT)
      end
    end

    it "shows an empty buffer after deleting the last one" do
      with_file(DOCUMENT) do |path, dir|
        app = app(dir, path)
        command(app, "bd")
        app.buffer.to_s.strip.should eq("")
        app.buffer.path.should be_nil
        Drive.lines(app).size.should eq(20)
        command(app, "q").should eq(Calamus::TUI::QUIT)
      end
    end

    it "sets wrapping and line numbers in both views" do
      with_file("# Title\n\n```\n#{"word " * 30}\n```\n") do |path, dir|
        app = app(dir, path)
        Drive.press(app, "alt+r")
        plain = screen(app)
        command(app, "set numbers on")
        numbered = screen(app)
        numbered.should_not eq(plain)
        command(app, "set numbers off")
        screen(app).should eq(plain)
        app.editor.show_line_numbers?.should be_false
        command(app, "set wrap on")
        wrapped = screen(app)
        command(app, "set wrap off")
        screen(app).should_not eq(wrapped)
        Drive.press(app, "alt+r")
        unwrapped = screen(app)
        command(app, "set wrap on")
        screen(app).should_not eq(unwrapped)
      end
    end

    it "goes to a line by number" do
      with_file("a\nb\nc\nd\n", ".txt") do |path, dir|
        app = app(dir, path)
        command(app, "3")
        app.editor.session.selections.main.cursor.line.to_i.should eq(2)
      end
    end

    it "reports unknown commands" do
      with_file("a\n", ".txt") do |path, dir|
        app = app(dir, path)
        command(app, "nonsense")
        screen(app).should contain("nonsense")
      end
    end
  end

  describe "#configure" do
    it "sets options and binds keys" do
      app = Calamus::App.new(Path[Dir.tempdir])
      app.configure("# comment\n\nset theme light\nbind ctrl+t bn\n")
      app.theme.should eq("light")
    end

    it "names the line that failed" do
      app = Calamus::App.new(Path[Dir.tempdir])
      expect_raises(Calamus::Error, /\Aline 2: /) { app.configure("set wrap on\nnonsense\n") }
    end
  end

  describe "the auto theme" do
    light = TUIUtil::ColorsMsg.new(TUIUtil::Color.rgb(255, 255, 255), TUIUtil::Color.rgb(0, 0, 0))
    dark = TUIUtil::ColorsMsg.new(TUIUtil::Color.rgb(0, 0, 0), TUIUtil::Color.rgb(255, 255, 255))

    it "follows the terminal in both views" do
      with_file(DOCUMENT) do |path, dir|
        app = Calamus::App.new(Path[dir], paging: true)
        app.open(path)
        test = TUIUtil::Test.new(app, 60, 20, alt_screen: true)
        app.theme.should eq("dark")
        x, y = test.find("Middle").should_not be_nil
        before = test.cell(x, y).fg
        test.send(light)
        app.theme.should eq("light")
        app.editor.theme.should eq("light")
        test.cell(x, y).fg.should_not eq(before)
        test.send(dark)
        test.cell(x, y).fg.should eq(before)
      end
    end

    it "gives way to a chosen theme until it is set again" do
      app = Calamus::App.new(Path[Dir.tempdir])
      app.configure("set theme dracula\n")
      app.update(light)
      app.theme.should eq("dracula")
      app.configure("set theme auto\n")
      app.theme.should eq("light")
      app = Calamus::App.new(Path[Dir.tempdir], theme: "dark")
      app.update(light)
      app.theme.should eq("dark")
    end

    it "stays when a theme cannot be used" do
      app = Calamus::App.new(Path[Dir.tempdir])
      expect_raises(Calamus::Error) { app.theme = "nope" }
      app.update(light)
      app.theme.should eq("light")
    end
  end

  describe "#text_cursor" do
    it "follows the main cursor and turns into a bar while inserting" do
      with_file("one\ntwo\n", ".txt") do |path, dir|
        app = app(dir, path)
        start = app.text_cursor.should_not be_nil
        start.shape.should eq(Calamus::TUI::TextCursor::Shape::BlinkingBlock)
        Drive.press(app, "j", "l")
        moved = app.text_cursor.should_not be_nil
        {moved.x, moved.y}.should eq({start.x + 1, start.y + 1})
        Drive.press(app, "i")
        app.text_cursor.should_not(be_nil).shape.should eq(Calamus::TUI::TextCursor::Shape::BlinkingBar)
      end
    end

    it "leaves the cell behind the bar unstyled while inserting" do
      with_file("one\n", ".txt") do |path, dir|
        app = app(dir, path)
        selected = "\e[97;44mo"
        app.view.should contain(selected)
        Drive.press(app, "i")
        app.view.should_not contain(selected)
      end
    end

    it "moves to the command line" do
      with_file("one\n", ".txt") do |path, dir|
        app = app(dir, path)
        Drive.press(app, ":")
        type(app, "ab")
        cursor = app.text_cursor.should_not be_nil
        {cursor.x, cursor.y}.should eq({3, 19})
      end
    end

    it "is hidden in the rendered view" do
      with_file(DOCUMENT) do |path, dir|
        app = app(dir, path)
        Drive.press(app, "alt+r")
        app.rendered?.should be_true
        app.text_cursor.should be_nil
      end
    end
  end

  describe "drops" do
    it "opens dropped files and shows the first" do
      with_file("one\n", ".txt") do |path, dir|
        first = File.join(dir, "a b.txt")
        second = File.join(dir, "second.txt")
        File.write(first, "first\n")
        File.write(second, "second\n")
        app = app(dir, path)
        drop(app, 5, 0, "text/uri-list", Calamus::TUI::DragDrop.uri_list([first, second]))
        app.buffer.to_s.should eq("first\n")
        command(app, "bn")
        app.buffer.to_s.should eq("second\n")
      end
    end

    it "inserts dropped text at the pointer" do
      with_file("one\ntwo\n", ".txt") do |path, dir|
        app = app(dir, path)
        start = app.text_cursor.should_not be_nil
        drop(app, start.x + 1, start.y + 1, "text/plain", "XY")
        app.buffer.to_s.should eq("one\ntXYwo\n")
      end
    end

    it "leaves the buffer alone when text lands on the rendered view" do
      with_file(DOCUMENT) do |path, dir|
        app = app(dir, path)
        Drive.press(app, "alt+r")
        app.update(Calamus::TUI::DragMsg.new(:dropped, 3, 3, ["text/plain"]))
        app.buffer.to_s.should eq(DOCUMENT)
      end
    end

    it "reports a drop without local files" do
      with_file("one\n", ".txt") do |path, dir|
        app = app(dir, path)
        drop(app, 5, 0, "text/uri-list", "https://example.org/\r\n")
        app.buffer.to_s.should eq("one\n")
        screen(app).should contain("no local files dropped")
      end
    end
  end
end

describe "Calamus::CLI.location" do
  it "splits a line and column off a path" do
    Calamus::CLI.location("a.cr").should eq({"a.cr", nil, 1})
    Calamus::CLI.location("a.cr:12").should eq({"a.cr", 12, 1})
    Calamus::CLI.location("a.cr:12:3").should eq({"a.cr", 12, 3})
    Calamus::CLI.location("a:b").should eq({"a:b", nil, 1})
  end
end
