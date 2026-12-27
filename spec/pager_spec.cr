require "./spec_helper"
require "compress/gzip"

describe "Calamus::Pager.file" do
  it "reads the file a path names" do
    path = File.tempname("pager", ".md")
    File.write(path, "# Hi\n")
    Calamus::Pager.file(path).should eq("# Hi\n")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "gunzips .gz files" do
    path = File.tempname("pager", ".1.gz")
    File.open(path, "w") { |f| Compress::Gzip::Writer.open(f, &.print(".TH X 1\n")) }
    Calamus::Pager.file(path).should eq(".TH X 1\n")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "returns nil for text that names no file" do
    Calamus::Pager.file("just some text").should be_nil
    Calamus::Pager.file(Dir.tempdir).should be_nil
    Calamus::Pager.file("a\nb").should be_nil
  end

  it "reports gzip data it cannot read" do
    path = File.tempname("pager", ".gz")
    File.write(path, "x")
    expect_raises(Calamus::Error, "unable to read #{path}: invalid gzip data") { Calamus::Pager.file(path) }
  ensure
    File.delete(path) if path && File.exists?(path)
  end
end

private def pager_model(src : String, *, rendered = false, wrap = true, mode = Calamus::Pager::CodeMode::Wrap,
                        width = 40, height = 14) : Calamus::Pager::Model
  viewport = Calamus::Widgets::Viewport.new(0, 0)
  viewport.style = Calamus::Style.new.border(Calamus::Border::ROUNDED).padding(0, 1)
  model = Calamus::Pager::Model.new(viewport, src, Calamus::Pager.renderer(src, "dark"), rendered: rendered,
    show_line_numbers: true, line_number_style: Calamus::Style.new, soft_wrap: wrap, match_style: Calamus::Style.new.bold,
    match_highlight_style: Calamus::Style.new.reverse, code_mode: mode)
  model.update(Calamus::TUI::ResizeMsg.new(width, height))
  model
end

private def press(model : Calamus::Pager::Model, *keys : String) : Calamus::TUI::Cmd?
  cmd = nil
  keys.each do |k|
    name = k.split('+').last
    key = if k.size == 1
            Calamus::TUI::Key.char(k[0])
          elsif !k.includes?('+') || name.size > 1
            Calamus::TUI::Key.new(name, ctrl: k.includes?("ctrl+"), alt: k.includes?("alt+"))
          else
            Calamus::TUI::Key.new(name.downcase, alt: true, shift: k.includes?("shift+"))
          end
    cmd = model.update(Calamus::TUI::KeyMsg.new(key))
  end
  cmd
end

private def type(model : Calamus::Pager::Model, text : String) : Nil
  text.each_char { |c| press(model, c.to_s) }
  press(model, "enter")
end

private def screen(model : Calamus::Pager::Model) : String
  Calamus::Ansi.strip(model.view)
end

CODE_DOC = "# Title\n\nSome text.\n\n```crystal\n" +
           (1..12).map { |i| "line #{i} of code that is rather long and goes on" }.join('\n') + "\n```\n\nafter (a word) end\n"

describe Calamus::Pager::Model do
  it "moves and selects with Kakoune's keys" do
    model = pager_model("alpha beta\ngamma delta\nepsilon\n")
    press(model, "w")
    model.selected.should eq(["alpha "])
    press(model, "j", "x")
    model.selected.should eq(["gamma delta\n"])
    press(model, "%", "s")
    type(model, "\\w+a")
    model.selected.should eq(%w(alpha beta gamma delta))
  end

  it "searches in Kakoune's regex dialect and moves to the next match" do
    model = pager_model("one fit\ntwo fit\nthree fit\n")
    press(model, "/")
    type(model, "f.t")
    model.selected.should eq(["fit"])
    press(model, "n", "x")
    model.selected.should eq(["two fit\n"])
    press(model, "alt+n", "x")
    model.selected.should eq(["one fit\n"])
  end

  it "takes counts, goto and pending character keys" do
    model = pager_model("a\nb\nc (x y) d\ne\n")
    press(model, "3", "g", "x")
    model.selected.should eq(["c (x y) d\n"])
    press(model, ";", "g", "h", "f", "(", "alt+i", "b")
    model.selected.should eq(["x y"])
    press(model, "g", "e", "x")
    model.selected.should eq(["e\n"])
  end

  it "reports what goes wrong in the footer instead of raising" do
    model = pager_model("text\n")
    press(model, "/")
    type(model, "(")
    screen(model).lines.last.should_not contain("hjkl")
    press(model, "/")
    type(model, "nowhere")
    screen(model).lines.last.should_not contain("hjkl")
    press(model, "j")
    screen(model).lines.last.should contain("hjkl")
  end

  it "keeps code lines whole and cuts them with … in cut mode" do
    model = pager_model(CODE_DOC, rendered: true, mode: Calamus::Pager::CodeMode::Cut)
    lines = screen(model).lines
    lines.count(&.includes?("line 1 of code")).should eq(1)
    lines.find!(&.includes?("line 1 of code")).should contain("…")
  end

  it "wraps code lines with the block's indent in wrap mode" do
    model = pager_model(CODE_DOC, rendered: true)
    lines = screen(model).lines
    first = lines.index!(&.includes?("line 1 of code"))
    indent = lines[first].index!("line")
    lines[first + 1][indent - 1].should eq(' ')
    lines[first + 1][indent].should_not eq(' ')
  end

  it "scrolls a code block sideways to the cursor in scroll mode" do
    model = pager_model(CODE_DOC, rendered: true, mode: Calamus::Pager::CodeMode::Scroll)
    screen(model).should_not contain("goes on")
    press(model, "/")
    type(model, "goes on")
    model.selected.should eq(["goes on"])
    screen(model).should contain("goes on")
  end

  it "boxes long code blocks and follows the cursor into them" do
    model = pager_model(CODE_DOC, rendered: true, mode: Calamus::Pager::CodeMode::Box, height: 18)
    screen(model).should contain("── 1–")
    screen(model).should_not contain("line 9 ")
    press(model, "/")
    type(model, "line 9 ")
    screen(model).should contain("line 9 ")
    screen(model).should_not contain("line 1 ")
  end

  it "keeps searching the code a mode hides" do
    model = pager_model(CODE_DOC, rendered: true, mode: Calamus::Pager::CodeMode::Cut)
    press(model, "/")
    type(model, "goes on")
    model.selected.should eq(["goes on"])
  end

  it "cycles code modes, wrapping and the raw view, keeping the cursor's line" do
    model = pager_model("one\ntwo\nthree\n", rendered: false)
    press(model, "2", "g", "alt+c")
    screen(model).should contain("code blocks: cut")
    press(model, "ctrl+w", "x")
    model.selected.should eq(["two\n"])
  end

  it "runs pager commands from the prompt" do
    model = pager_model(CODE_DOC, rendered: true)
    press(model, ":")
    type(model, "code cut")
    screen(model).lines.count(&.includes?("line 1 of code")).should eq(1)
    press(model, ":")
    type(model, "4")
    press(model, "x")
    model.selected.should eq(["  Some text.\n"])
    press(model, ":")
    press(model, "q")
    press(model, "enter").should_not be_nil
  end

  it "completes commands and shows what they take" do
    model = pager_model(CODE_DOC, rendered: true)
    press(model, ":", "c", "o", "tab")
    screen(model).should contain(":code ")
    screen(model).should contain("code [wrap|cut|scroll|box]")
    press(model, "s", "tab")
    screen(model).should contain(":code scroll ")
    press(model, "esc", ":")
    type(model, "nope")
    screen(model).should contain("unknown command: nope")
  end

  it "goes to content lines past wrapped ones" do
    model = pager_model("short\n" + "long " * 20 + "\nthird\nfourth\n")
    press(model, "3", "g", "x")
    model.selected.should eq(["third\n"])
    press(model, ":")
    type(model, "4")
    press(model, "x")
    model.selected.should eq(["fourth\n"])
  end

  it "copies content lines without wrapping breaks or code indent" do
    model = pager_model("short\n" + "long " * 20 + "\nthird\n")
    press(model, "%")
    model.copied.should eq("short\n" + "long " * 20 + "\nthird\n")
    model = pager_model(CODE_DOC, rendered: true)
    press(model, "/")
    type(model, "line 2 ")
    press(model, "x")
    model.copied.should eq("line 2 of code that is rather long and goes on\n")
  end

  it "keeps the cursor on its line while cycling code modes in a document" do
    model = pager_model(CODE_DOC, rendered: true)
    press(model, "/")
    type(model, "line 11 ")
    press(model, "alt+c", "x")
    model.selected[0].should contain("line 11 ")
    press(model, "alt+c", "alt+c", "x")
    model.selected[0].should contain("line 11 ")
  end

  it "places the cursor with a click and selects with a drag" do
    model = pager_model("one two three\nfour five six\n")
    # The frame takes a column and the padding one more, then the gutter seven.
    model.update(Calamus::TUI::MouseMsg.new(:left, 13, 1))
    model.selected.should eq(["t"])
    model.update(Calamus::TUI::MouseMsg.new(:left, 12, 2, motion: true))
    model.selected.should eq(["two three\nfour"])
  end

  it "scrolls the help pane and closes it" do
    model = pager_model("text\n", height: 10)
    press(model, "f1")
    screen(model).should contain("Move")
    screen(model).should contain("j/k scroll")
    press(model, "j")
    screen(model).should_not contain("Move")
    press(model, "q").should be_nil
    screen(model).should_not contain("j/k scroll")
    press(model, "q").should_not be_nil
  end
end

describe "Calamus::Pager.paint" do
  it "draws styles over columns and pads past the end" do
    painted = Calamus::Pager.paint("abc", [Calamus::Pager::Paint.new(1, 2, Calamus::Style.new.reverse),
                                           Calamus::Pager::Paint.new(3, 4, Calamus::Style.new.bold)])
    Calamus::Ansi.strip(painted).should eq("abc ")
    painted.should contain("\e[7mb")
  end
end

describe "the pager's scrollbar" do
  source = (1..100).join('\n') { |i| "line #{i}" }
  thumb = ->(model : Calamus::Pager::Model) do
    Drive.lines(model).each_index.select { |y| Drive.lines(model)[y].ends_with?('┃') }.to_a
  end

  it "shows only when asked and when the text is longer than the view" do
    thumb.call(pager_model(source)).should be_empty
    short = pager_model("one\n")
    short.scrollbar = true
    thumb.call(short).should be_empty
    model = pager_model(source)
    model.scrollbar = true
    thumb.call(model).should eq([1])
    Drive.lines(model)[0..-2].max_of { |line| Calamus::Ansi.width(line) }.should eq(40)
  end

  it "follows the text and drags it, with the cursor in view" do
    model = pager_model(source)
    model.scrollbar = true
    press(model, "g", "j")
    thumb.call(model).should eq([11])
    model.update(Calamus::TUI::MouseMsg.new(:left, 39, 11))
    model.update(Calamus::TUI::MouseMsg.new(:left, 20, 1, motion: true))
    screen(model).should contain("line 1 ")
    model.content_line.should be < 11
    model.update(Calamus::TUI::MouseMsg.new(:left, 20, 40, motion: true))
    screen(model).should contain("line 100")
    model.update(Calamus::TUI::MouseMsg.new(:left, 20, 40, release: true))
    model.selected.size.should eq(1)
    model.update(Calamus::TUI::MouseMsg.new(:left, 20, 1, motion: true))
    screen(model).should contain("line 100")
  end
end

describe "the pager on combined characters" do
  it "takes a clicked one whole" do
    family = "👩‍👩‍👧"
    model = pager_model("a#{family}b\n")
    model.update(Calamus::TUI::MouseMsg.new(:left, 11, 1))
    model.copied.should eq(family)
  end
end

describe Calamus::Pager::CommandTable do
  table = Calamus::Pager::CommandTable.new
  ran = [] of Array(String)
  record_run = ->(args : Array(String)) : Calamus::TUI::Cmd? { ran << args; nil }
  table << Calamus::Pager::CommandSpec.new("fold", "[box|full]", "fold", record_run, choices: %w(box full))
  table << Calamus::Pager::CommandSpec.new("full", "", "full", record_run)
  table << Calamus::Pager::CommandSpec.new("quit", "", "quit", record_run, aliases: %w(q))

  it "runs a command by name or alias with its arguments" do
    ran.clear
    table.run("fold box 3")
    table.run("q")
    ran.should eq([["box", "3"], [] of String])
    expect_raises(Calamus::Pager::CommandError, "unknown command: nope") { table.run("nope") }
  end

  it "completes names and choices as far as they agree" do
    table.complete("f").should eq("f")
    table.complete("fo").should eq("fold ")
    table.complete("fold f").should eq("fold full ")
    table.complete("q").should eq("quit ")
    table.complete("fold box 3").should eq("fold box 3")
  end

  it "hints at the commands and choices left" do
    table.hint("f").should eq("fold full")
    table.hint("fol").should eq("fold [box|full] — fold")
    table.hint("fold b").should eq("box")
    table.hint("x").should eq("no command starts with x")
  end
end

describe "Calamus::Pager::Model focus" do
  it "hides the cursor while unfocused and keeps real selections" do
    model = pager_model("alpha\nbeta\n")
    model.view.should contain "\e[7m"
    model.focused = false
    model.view.should_not contain "\e[7m"
    press(model, "x")
    model.view.should contain "\e[1m"
    model.focused = true
    model.view.should contain "\e[7m"
  end
end

describe "Calamus::Pager::Model rendered and raw" do
  source = "# One\n\n" + (1..12).map { |i| "Paragraph #{i} with *some* words that wrap in a narrow window.\n\n" }.join + "## Last\n\nend here\n"

  it "keeps the source line when the view toggles" do
    [30, 60, 100].each do |width|
      model = pager_model(source, width: width)
      lines = source.lines
      lines.each_with_index do |text, line|
        next if text.empty?
        model.goto_source(line)
        model.source_line.should eq(line)
        press(model, "alt+r")
        model.rendered?.should be_true
        model.source_line.should eq(line)
        press(model, "alt+r")
        model.rendered?.should be_false
        model.source_line.should eq(line)
      end
    end
  end

  it "keeps the source line when the rendered text is resized" do
    model = pager_model(source, rendered: true, width: 100)
    model.goto_source(10)
    model.update(Calamus::TUI::ResizeMsg.new(30, 14))
    model.source_line.should eq(10)
  end
end

describe "Calamus::Pager.drop_overstrikes" do
  it "drops the characters typed over" do
    Calamus::Pager.drop_overstrikes("N\bNA\bAME _\bx").should eq("NAME x")
  end
end
