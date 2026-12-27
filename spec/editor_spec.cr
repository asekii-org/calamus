require "./spec_helper"

private alias Editor = Calamus::Widgets::Editor
private alias Mouse = Calamus::TUI::MouseMsg

private def editor(text : String, width = 40, height = 8) : Editor
  editor = Editor.new(text)
  editor.width = width
  editor.height = height
  editor.focus
  editor
end

private def click(e : Editor, x : Int32, y : Int32, *, release = false, motion = false, shift = false) : Nil
  e.update(Mouse.new(Mouse::Button::Left, x, y, release: release, motion: motion, shift: shift))
end

private def selected(e : Editor) : Array(String)
  texts = [] of String
  e.session.selections.each { |s| texts << e.session.buffer.string(s.min..s.max) }
  texts
end

private FOLDING = "def one\n  first\n  second\nend\ndef two\n  third\nend\nlast\n"

# Returns an editor of *text* in Ruby, which needs the grammar to be installed.
private def ruby(text = FOLDING, width = 40, height = 12) : Editor
  pending!("no Ruby grammar") unless TextEditUtil::SyntaxLanguage["ruby"]?
  e = editor(text, width, height)
  e.language = "ruby"
  e
end

private def cursor(e : Editor) : {Int32, Int32}
  coord = e.session.selections.main.cursor
  {coord.line.to_i, coord.column.to_i}
end

describe Calamus::Widgets::Editor do
  describe "folds" do
    it "marks them beside the line numbers" do
      e = ruby
      Drive.lines(e)[0].should eq "  1 ▾ def one"
      Drive.lines(e)[1].should eq "  2     first"
      e.show_line_numbers = false
      Drive.lines(e)[0].should eq " def one"
    end

    it "keeps the gutter narrow without a syntax" do
      Drive.lines(editor(FOLDING))[0].should eq "  1 def one"
    end

    it "closes and opens one by a press on its marker" do
      e = ruby
      e.pointer_shape(4, 0).should eq VTUtil::PointerShape::Pointer
      e.pointer_shape(4, 1).should eq VTUtil::PointerShape::Text
      click(e, 4, 4)
      Drive.lines(e)[4].should eq "  5 ▸ def two ⋯ 2 lines"
      Drive.lines(e)[5].should eq "  8   last"
      click(e, 4, 4, release: true)
      cursor(e).should eq({0, 0})
      click(e, 4, 4)
      Drive.lines(e)[5].should eq "  6     third"
      Drive.widest(e).should be <= 40
    end

    it "closes the one around the cursor by key and moves the cursor out" do
      e = ruby
      Drive.press(e, "j", "j", "l", "l", "l", "alt+z")
      cursor(e).should eq({0, 3})
      Drive.lines(e)[1].should start_with "  5"
      Drive.press(e, "alt+z")
      Drive.lines(e)[1].should start_with "  2"
    end

    it "closes and opens all" do
      e = ruby
      Drive.press(e, "-")
      Drive.lines(e)[0..2].map(&.[0, 3]).should eq ["  1", "  5", "  8"]
      Drive.press(e, "+")
      Drive.lines(e)[7].should start_with "  8"
    end

    it "says when there is none" do
      e = editor("plain")
      Drive.press(e, "alt+z")
      Drive.lines(e).last.should contain "no fold here"
    end

    it "counts a closed one as one line in moves" do
      e = ruby
      Drive.press(e, "l", "l", "l", "l", "-", "j")
      cursor(e).should eq({4, 4})
      Drive.press(e, "j")
      cursor(e)[0].should eq 7
      Drive.press(e, "2", "k")
      cursor(e).should eq({0, 4})
      Drive.press(e, "J")
      selected(e).should eq ["one\n  first\n  second\nend\ndef t"]
      Drive.lines(e)[1].should start_with "  5 ▸"
    end

    it "is passed in insert mode" do
      e = ruby
      Drive.press(e, "-", "i", "down", "X")
      e.value.should contain "Xdef two"
      e.inserting?.should be_true
      Drive.lines(e)[1].should start_with "│ 5 ▸"
    end

    it "opens for an undo inside" do
      e = ruby
      Drive.press(e, "j", "i", "X", "esc", "alt+z", "g", "j")
      Drive.lines(e)[0].should contain "▸"
      Drive.press(e, "u")
      e.value.should eq FOLDING
      cursor(e)[0].should eq 1
      Drive.lines(e)[1].should end_with "  first"
    end

    it "opens for a search and a jump inside" do
      e = ruby
      Drive.press(e, "-", "/", "t", "h", "i", "enter")
      cursor(e)[0].should eq 5
      Drive.lines(e)[0].should contain "▸"
      Drive.lines(e)[1].should contain "▾"
      Drive.press(e, "-")
      e.goto_line(2)
      cursor(e)[0].should eq 2
      e.top_line.should eq 2
    end

    it "stays closed over edits before it and while text does not parse" do
      e = ruby
      click(e, 4, 4)
      Drive.press(e, "O", "d", "e", "f")
      Drive.lines(e)[5].should start_with "  6 ▸ def two"
      Drive.press(e, "backspace", "backspace", "backspace", "esc")
      Drive.lines(e)[5].should start_with "  6 ▸ def two"
      Drive.press(e, "u")
      Drive.lines(e)[4].should start_with "  5 ▸ def two"
    end

    it "shows the label behind the last row of a wrapped line" do
      e = ruby("def long(aaaaaaaa, bbbbbbbb)\n  x\n  y\nend\n", 24)
      Drive.press(e, "-")
      Drive.lines(e)[0].should eq "  1 ▸ def"
      Drive.lines(e)[2].should contain "bbbbbbbb) ⋯"
      Drive.widest(e).should be <= 24
      click(e, 4, 1)
      Drive.lines(e)[0].should contain "▸"
    end
  end

  describe "text" do
    it "ends the value in a newline" do
      editor("a\nb").value.should eq "a\nb\n"
      Editor.new.value.should eq "\n"
    end

    it "replaces the value in one undo step" do
      e = editor("one\ntwo")
      e.value = "three"
      e.value.should eq "three\n"
      Drive.press(e, "u")
      e.value.should eq "one\ntwo\n"
    end

    it "knows whether the text was saved" do
      e = editor("one")
      e.modified?.should be_false
      Drive.press(e, "x", "d")
      e.modified?.should be_true
      Drive.press(e, "u")
      e.modified?.should be_false
      Drive.press(e, "x", "d")
      e.mark_saved
      e.modified?.should be_false
    end

    it "opens a file" do
      file = File.tempfile("editor", ".txt", &.print("from disk\n"))
      begin
        Editor.open(file.path).value.should eq "from disk\n"
      ensure
        file.delete
      end
    end
  end

  describe "keys" do
    it "types only in insert mode" do
      e = editor("abc")
      Drive.press(e, "i", "X", "Y")
      e.inserting?.should be_true
      e.value.should eq "XYabc\n"
      Drive.press(e, "esc")
      e.inserting?.should be_false
    end

    it "types spaces" do
      e = editor("abc")
      Drive.press(e, "i")
      Drive.type_ahead(e, "x y ")
      e.value.should eq "x y abc\n"
    end

    it "undoes an insertion in one step" do
      e = editor("abc")
      Drive.press(e, "i", "X", "enter", "Y", "backspace", "Z", "esc", "u")
      e.value.should eq "abc\n"
      Drive.press(e, "U")
      e.value.should eq "X\nZabc\n"
    end

    it "splits an insertion into undo steps with ctrl+u" do
      e = editor("abc")
      Drive.press(e, "i", "X", "ctrl+u", "Y")
      e.inserting?.should be_true
      Drive.press(e, "esc", "u")
      e.value.should eq "Xabc\n"
    end

    it "edits at every selection" do
      e = editor("one\ntwo\nthree")
      Drive.press(e, "%", "alt+s", "I", "-", "esc")
      e.value.should eq "-one\n-two\n-three\n"
    end

    it "takes counts" do
      e = editor("one two three four")
      Drive.press(e, "2", "w", "d")
      e.value.should eq "one three four\n"
    end

    it "keeps the indent on a new line" do
      e = editor("\tabc")
      Drive.press(e, "A", "enter", "x")
      e.value.should eq "\tabc\n\tx\n"
    end

    it "yanks, pastes and replaces" do
      e = editor("one two")
      Drive.press(e, "e", "y", "g", "l", "p")
      e.value.should eq "one twoone\n"
    end

    it "changes case and replaces characters" do
      e = editor("abc")
      Drive.press(e, "e", "~")
      e.value.should eq "ABC\n"
      Drive.press(e, "r", "z")
      e.value.should eq "zzz\n"
    end

    it "records and replays macros" do
      e = editor("a\na\na")
      Drive.press(e, "Q", "i", "-", "esc", "j", "g", "h", "Q", "q")
      e.value.should eq "-a\n-a\na\n"
    end

    it "searches" do
      e = editor("one two three two")
      Drive.press(e, "/", "t", "w", "o", "enter")
      selected(e).should eq ["two"]
      e.session.selections.main.min.column.to_i.should eq 4
      Drive.press(e, "n")
      e.session.selections.main.min.column.to_i.should eq 14
    end

    it "reports a failed command and keeps the text" do
      e = editor("one")
      Drive.press(e, "/", "z", "enter")
      e.value.should eq "one\n"
      Drive.lines(e).last.should contain "no matches found"
    end

    it "keeps a long message apart from the position" do
      e = editor("one", width: 30)
      Drive.press(e, "/", "(", "[", "enter")
      Drive.lines(e).last.should match(/… 1:1 ?$/)
    end

    it "keeps the cursor at the line end on up and down while inserting" do
      e = editor("one\nm29")
      Drive.press(e, "g", "j", "A", "down")
      e.session.selections.main.cursor.column.to_i.should eq 3
      Drive.press(e, "up")
      e.session.selections.main.cursor.column.to_i.should eq 3
    end

    it "ignores keys without focus" do
      e = editor("one")
      e.blur
      Drive.press(e, "x", "d")
      e.value.should eq "one\n"
    end

    it "takes other keys from the host" do
      e = editor("one")
      e.keymap.bind("X", TextEditUtil::Keys.plain(TextEditUtil::Actions::Delete.new))
      Drive.press(e, "x", "X")
      e.value.should eq "\n"
      e.keymap.unbind("X")
      e.keymap["X"]?.should be_nil
      Editor::Keymap.modal["X"]?.should be_nil
    end
  end

  describe "paste" do
    it "inserts pasted text in both modes as one undo step" do
      e = editor("abc")
      Drive.paste(e, "1\r\n2")
      e.value.should eq "1\n2abc\n"
      e.inserting?.should be_false
      Drive.press(e, "u")
      e.value.should eq "abc\n"
      Drive.press(e, "i")
      Drive.paste(e, "x\ty")
      e.value.should eq "x\tyabc\n"
    end

    it "pastes at every selection" do
      e = editor("a\nb")
      Drive.press(e, "%", "alt+s")
      Drive.paste(e, "> ")
      e.value.should eq "> a\n> b\n"
    end
  end

  describe "view" do
    it "fills its size exactly" do
      e = editor("one\n" + "long " * 30, 30, 6)
      Drive.lines(e).size.should eq 6
      Drive.widest(e).should be <= 30
    end

    it "wraps tabs and wide characters" do
      e = editor("\t日本語日本語", 20, 6)
      e.show_line_numbers = false
      e.show_changes = false
      Drive.widest(e).should be <= 20
      Drive.lines(e)[0..1].join.gsub(/\s/, "").should eq "日本語日本語"
    end

    it "scrolls sideways without wrapping" do
      e = editor("0123456789" * 5, 20, 4)
      e.soft_wrap = false
      Drive.lines(e)[1].should_not contain "0"
      Drive.press(e, "g", "l")
      Drive.lines(e)[0].should end_with "9"
      Drive.widest(e).should be <= 20
    end

    it "keeps the cursor in sight" do
      e = editor((1..100).join('\n') { |i| "line #{i}" })
      Drive.press(e, "g", "j")
      Drive.lines(e).join('\n').should contain "line 100"
      Drive.press(e, "g", "g")
      Drive.lines(e)[0].should contain "line 1"
    end

    it "never draws control characters raw" do
      e = editor("a\e[31mb")
      e.view.should_not contain "\e[31mb"
      Drive.lines(e)[0].should contain "[31mb"
    end

    it "marks changed lines until they are saved" do
      e = editor("one\ntwo")
      Drive.press(e, "o", "x", "esc")
      Drive.lines(e)[1].should start_with "│"
      Drive.lines(e)[0].should_not start_with "│"
      e.mark_saved
      Drive.lines(e)[1].should_not start_with "│"
    end

    it "shows mode, state and position" do
      e = editor("one")
      Drive.lines(e).last.should contain "NORMAL"
      Drive.press(e, "i", "x")
      status = Drive.lines(e).last
      status.should contain "INSERT"
      status.should contain "[+]"
      status.should contain "1:2"
    end

    it "draws text plain without a grammar" do
      e = editor("def a")
      e.language = "no-such-language"
      Drive.lines(e)[0].should contain "def a"
    end
  end

  describe "completion" do
    it "offers words and cycles through them" do
      e = editor("alphabet alpine\n")
      Drive.press(e, "o", "a", "l", "p")
      Drive.lines(e).join('\n').scan("alpine").size.should eq 2
      Drive.press(e, "tab")
      first = e.value.lines.last
      Drive.press(e, "tab")
      second = e.value.lines.last
      [first, second].sort.should eq ["alphabet", "alpine"]
      Drive.press(e, "shift+tab")
      e.value.lines.last.should eq first
    end

    it "indents with tab when nothing completes" do
      e = editor("")
      Drive.press(e, "i", "tab", "x")
      e.value.should eq "    x\n"
    end
  end

  describe "mouse" do
    it "selects by click, drag, word and line" do
      e = editor("one two\nthree")
      click(e, 8, 0)
      selected(e).should eq ["t"]
      click(e, 10, 0, motion: true)
      click(e, 10, 0, release: true)
      selected(e).should eq ["two"]
      click(e, 5, 1)
      click(e, 5, 1, release: true)
      click(e, 5, 1)
      selected(e).should eq ["three"]
      click(e, 5, 1, release: true)
      click(e, 5, 1)
      selected(e).should eq ["three\n"]
    end

    it "extends with shift" do
      e = editor("one two")
      click(e, 4, 0)
      click(e, 4, 0, release: true)
      click(e, 6, 0, shift: true)
      selected(e).should eq ["one"]
    end

    it "scrolls by wheel without moving the cursor" do
      e = editor((1..100).join('\n') { |i| "line #{i}" })
      e.update(Mouse.new(Mouse::Button::WheelDown, 5, 2))
      Drive.lines(e)[0].should contain "line 4"
      e.session.selections.main.cursor.line.to_i.should eq 0
    end
  end

  it "stays quick in a large file" do
    e = editor((1..200_000).join('\n') { |i| "line #{i}" })
    elapsed = Time.measure do
      Drive.press(e, "g", "e", "i")
      50.times do
        Drive.press(e, "x")
        e.view
      end
    end
    elapsed.should be < 5.seconds
  end
end
