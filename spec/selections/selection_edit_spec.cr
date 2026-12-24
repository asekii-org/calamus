require "../spec_helper"

# Types *text* one character at a time, as Kakoune's tests do.
def type_text(list : SelectionList, text : String) : Nil
  text.each_char { |char| list.insert(char.to_s) }
end

describe SelectionList do
  describe "#insert" do
    it "types at the cursors" do
      # Kakoune test normal/insert
      list = marked_list("t\n")
      list.begin_insert(InsertMode::Insert)
      type_text(list, "inser")
      text_of(list.buffer).should eq("insert\n")
      list.describe.should eq("1.6,1.6")
    end

    it "inserts one string per cursor, reusing the last one" do
      list = SelectionList.new(Buffer.new("abc\n"), [sel(0, 0), sel(0, 1), sel(0, 2)])
      list.insert(["1", "2"])
      text_of(list.buffer).should eq("1a2b2c\n")
      list.to_a.should eq([sel(0, 1), sel(0, 3), sel(0, 5)])
    end

    it "pastes register contents per cursor while typing" do
      # Kakoune test normal/insert-replace
      list = marked_list("%(word1)%(word2)%(word3)%(word4)\n")
      register = list.contents
      list.begin_insert(InsertMode::Replace)
      type_text(list, "this was ")
      list.insert(register)
      type_text(list, " ")
      text_of(list.buffer).should eq("this was word1 this was word2 this was word3 this was word4 \n")
    end

    it "does nothing without strings" do
      list = SelectionList.new(Buffer.new("abc\n"), sel(0, 1))
      list.insert([] of String)
      text_of(list.buffer).should eq("abc\n")
    end
  end

  describe "#replace" do
    it "replaces the selected text" do
      # Kakoune test normal/replace
      list = marked_list("a\n")
      list.replace("b")
      text_of(list.buffer).should eq("b\n")
      list.main.should eq(sel(0, 0))
    end

    it "selects each replacement, keeping the direction" do
      list = marked_list("%(ab)-%(cd)\n")
      list.replace(["x", "yyy"])
      text_of(list.buffer).should eq("x-yyy\n")
      list.to_a.should eq([sel(0, 0), sel(0, 2, 0, 4)])

      backward = SelectionList.new(Buffer.new("ab\n"), sel(0, 1, 0, 0))
      backward.replace("xyz")
      backward.main.should eq(sel(0, 2, 0, 0))
    end

    it "selects the next character after an empty replacement" do
      list = marked_list("%(ab)c\n")
      list.replace("")
      text_of(list.buffer).should eq("c\n")
      list.main.should eq(sel(0, 0))
    end

    it "replaces merged duplicate selections at the buffer end" do
      # Kakoune regression 5316-crash-on-duplicate-cursor-replace-at-end
      list = SelectionList.new(Buffer.new("\n\n"), [sel(1, 0), sel(1, 0)])
      list.merge_overlapping
      list.replace("c")
      text_of(list.buffer).should eq("\nc\n")
    end

    it "keeps unmerged duplicate selections at the buffer end inside it" do
      list = SelectionList.new(Buffer.new("\n\n"), [sel(1, 0), sel(1, 0)])
      list.replace("c")
      text_of(list.buffer).should eq("\ncc\n")
      list.to_a.should eq([sel(1, 0, 1, 1), sel(1, 1)])
    end
  end

  describe "#erase" do
    it "erases the selected text" do
      # Kakoune test normal/delete
      list = marked_list("foo %(bar) baz\n")
      list.erase
      text_of(list.buffer).should eq("foo  baz\n")
      list.main.should eq(sel(0, 4))
    end

    it "merges overlapping selections first" do
      list = SelectionList.new(Buffer.new("abcd\n"), [sel(0, 0, 0, 2), sel(0, 1, 0, 3)])
      list.erase
      text_of(list.buffer).should eq("\n")
      list.to_a.should eq([sel(0, 0)])
    end
  end

  describe "#erase_before_cursors" do
    it "keeps selections apart" do
      # Kakoune regression 2861-backspace-merges-selections
      list = marked_list("%(fo)%(fo)%(fo)\n")
      list.begin_insert(InsertMode::Append)
      list.erase_before_cursors
      type_text(list, "oo")
      text_of(list.buffer).should eq("foofoofoo\n")
    end

    it "skips cursors at the buffer start" do
      list = SelectionList.new(Buffer.new("ab\n"), [sel(0, 0), sel(0, 2)])
      list.erase_before_cursors
      text_of(list.buffer).should eq("a\n")
      list.to_a.should eq([sel(0, 0), sel(0, 1)])
    end
  end

  describe "#erase_at_cursors" do
    it "erases the character at each cursor" do
      list = SelectionList.new(Buffer.new("abc\n"), [sel(0, 1, 0, 0), sel(0, 2)])
      list.erase_at_cursors
      text_of(list.buffer).should eq("b\n")
      list.to_a.should eq([sel(0, 0), sel(0, 1)])
    end
  end

  describe "#move_cursors" do
    it "moves by characters across lines, staying in the buffer" do
      buffer = Buffer.new("abc\ndef\n")
      list = SelectionList.new(buffer, sel(0, 1))
      list.move_cursors(CharCount.new(1))
      list.main.should eq(sel(0, 2))
      list.move_cursors(CharCount.new(2))
      list.main.should eq(sel(1, 0))
      list.move_cursors(CharCount.new(9))
      list.main.should eq(sel(1, 3))
      list.move_cursors(CharCount.new(-9), extend: true)
      list.main.should eq(sel(1, 3, 0, 0))
    end

    it "merges cursors that meet" do
      list = SelectionList.new(Buffer.new("abc\n"), [sel(0, 0), sel(0, 1)])
      list.move_cursors(CharCount.new(-1))
      list.to_a.should eq([sel(0, 0)])
    end

    it "moves by lines, aiming for the same column" do
      buffer = Buffer.new("abcdef\nab\nabcdef\n")
      list = SelectionList.new(buffer, sel(0, 4))
      list.move_cursors(LineCount.new(1))
      list.main.cursor.line.should eq(LineCount.new(1))
      list.main.cursor.should be < Coord.new(1, 3)
      list.move_cursors(LineCount.new(1))
      list.main.should eq(sel(2, 4))
      list.move_cursors(LineCount.new(-2), extend: true)
      list.main.should eq(sel(2, 4, 0, 4))
    end

    it "moves by lines onto line ends only when asked to" do
      list = SelectionList.new(Buffer.new("abcdef\nab\n"), sel(0, 4))
      list.move_cursors(LineCount.new(1))
      list.main.cursor.should eq(Coord.new(1, 1))
      list = SelectionList.new(Buffer.new("abcdef\nab\n"), sel(0, 4))
      list.move_cursors(LineCount.new(1), line_end: true)
      list.main.cursor.should eq(Coord.new(1, 2))
    end
  end

  describe "#begin_insert" do
    it "puts the cursors before the selections" do
      list = SelectionList.new(Buffer.new("abc\n"), sel(0, 0, 0, 2))
      list.begin_insert(InsertMode::Insert)
      list.main.should eq(sel(0, 2, 0, 0))
    end

    it "appends after the selections" do
      # Kakoune test normal/append
      list = marked_list("a\n")
      list.begin_insert(InsertMode::Append)
      type_text(list, "ppend")
      list.contents.should eq(["append\n"])
    end

    it "appends at the buffer end on a new line" do
      list = SelectionList.new(Buffer.new("a\n"), sel(0, 1))
      session = list.begin_insert(InsertMode::Append)
      text_of(list.buffer).should eq("a\n\n")
      list.main.should eq(sel(0, 1, 1, 0))
      type_text(list, "x")
      session.finish
      text_of(list.buffer).should eq("a\nx\n")
      list.contents.should eq(["\nx"])
    end

    it "appends at the line ends" do
      # Kakoune test normal/append-at-eol
      list = marked_list("A\n")
      list.begin_insert(InsertMode::AppendAtLineEnd)
      type_text(list, "PPEND")
      text_of(list.buffer).should eq("APPEND\n")

      multiline = SelectionList.new(Buffer.new("ab\ncd\n"), sel(1, 1, 0, 0))
      multiline.begin_insert(InsertMode::AppendAtLineEnd)
      multiline.main.should eq(sel(1, 2))
    end

    it "inserts at the first non-blank character of the lines" do
      # Kakoune test normal/insert-at-line-start
      list = marked_list("T\n")
      list.begin_insert(InsertMode::InsertAtLineBegin)
      type_text(list, "INSER")
      text_of(list.buffer).should eq("INSERT\n")

      indented = SelectionList.new(Buffer.new(" \tx\n  \n"), [sel(0, 3), sel(1, 1)])
      indented.begin_insert(InsertMode::InsertAtLineBegin)
      indented.to_a.should eq([sel(0, 2), sel(1, 0)])
    end

    it "replaces the selections" do
      # Kakoune test normal/change
      list = marked_list("c’est %(difficile).\n")
      list.begin_insert(InsertMode::Replace)
      type_text(list, "facile")
      text_of(list.buffer).should eq("c’est facile.\n")
    end

    it "opens lines below" do
      # Kakoune tests normal/open-below and normal/open-multiple-below
      list = marked_list("foo\n")
      list.begin_insert(InsertMode::OpenLineBelow)
      text_of(list.buffer).should eq("foo\n\n")
      list.main.should eq(sel(1, 0))

      multiple = marked_list("foo\n")
      multiple.begin_insert(InsertMode::OpenLineBelow, 3)
      type_text(multiple, "bar")
      text_of(multiple.buffer).should eq("foo\nbar\nbar\nbar\n")
      multiple.size.should eq(3)
      multiple.main_index.should eq(2)
    end

    it "opens lines above" do
      # Kakoune tests normal/open-above and normal/open-multiple-above
      list = marked_list("foo\n")
      list.begin_insert(InsertMode::OpenLineAbove)
      text_of(list.buffer).should eq("\nfoo\n")
      list.main.should eq(sel(0, 0))

      multiple = marked_list("foo\n")
      multiple.begin_insert(InsertMode::OpenLineAbove, 3)
      type_text(multiple, "bar")
      text_of(multiple.buffer).should eq("bar\nbar\nbar\nfoo\n")
    end

    it "opens lines for each selection" do
      list = SelectionList.new(Buffer.new("a\nb\n"), [sel(0, 0), sel(1, 0)], main_index: 0)
      list.begin_insert(InsertMode::OpenLineBelow, 2)
      text_of(list.buffer).should eq("a\n\n\nb\n\n\n")
      list.to_a.should eq([sel(1, 0), sel(2, 0), sel(4, 0), sel(5, 0)])
      list.main.should eq(sel(2, 0))
    end

    it "moves other lists over the opened lines" do
      # Kakoune regression 0-open-below-should-not-move-cursor-on-eol
      list = SelectionList.new(Buffer.new("foo\n"), sel(0, 3))
      list.dup.begin_insert(InsertMode::OpenLineBelow)
      list.update
      text_of(list.buffer).should eq("foo\n\n")
      list.describe.should eq("1.4,1.4")
    end

    it "rejects read-only buffers" do
      list = SelectionList.new(Buffer.new("a\n", read_only: true), sel(0, 0))
      expect_raises(ReadOnlyError) { list.begin_insert(InsertMode::Insert) }
    end
  end

  describe "InsertSession#finish" do
    it "moves appending cursors back onto the typed text" do
      list = SelectionList.new(Buffer.new("ab\n"), sel(0, 0))
      session = list.begin_insert(InsertMode::Append)
      session.mode.should eq InsertMode::Append
      session.selections.should be list
      type_text(list, "X")
      session.finish
      list.main.should eq(sel(0, 0, 0, 1))
      list.contents.should eq(["aX"])
    end

    it "leaves other modes alone" do
      list = SelectionList.new(Buffer.new("ab\n"), sel(0, 0))
      session = list.begin_insert(InsertMode::Insert)
      type_text(list, "X")
      session.finish
      list.main.should eq(sel(0, 1))
    end
  end

  describe "#paste" do
    it "pastes after the selections" do
      # Kakoune test normal/paste-after
      list = marked_list("-foo%(bar)-\n")
      register = list.contents
      list.erase
      list.paste(register)
      text_of(list.buffer).should eq("-foo-bar\n")
      list.main.should eq(sel(0, 5, 0, 7))
    end

    it "pastes before the selections" do
      # Kakoune test normal/paste-before
      list = marked_list("-foo-%(bar)\n")
      register = list.contents
      list.erase
      list.move_cursors(CharCount.new(-1))
      list.paste(register, PasteMode::Insert)
      text_of(list.buffer).should eq("-foobar-\n")
    end

    it "pastes whole lines on line boundaries" do
      after = SelectionList.new(Buffer.new("a\nb\n"), sel(0, 0))
      after.paste(["x\n"])
      text_of(after.buffer).should eq("a\nx\nb\n")
      after.main.should eq(sel(1, 0, 1, 1))

      before = SelectionList.new(Buffer.new("a\nb\n"), sel(1, 0))
      before.paste(["x\n"], PasteMode::Insert)
      text_of(before.buffer).should eq("a\nx\nb\n")
    end

    it "cycles through the strings" do
      list = SelectionList.new(Buffer.new("abc\n"), [sel(0, 0), sel(0, 1), sel(0, 2)])
      list.paste(["1", "2"])
      text_of(list.buffer).should eq("a1b2c1\n")
    end

    it "pastes after duplicate selections in turn" do
      # Kakoune regression 4779-crash-when-pasting-with-multiple-overlapping-selections
      list = SelectionList.new(Buffer.new("../\n"), Array.new(10) { sel(0, 0, 0, 2) })
      list.paste(["../"])
      text_of(list.buffer).should eq("../" * 11 + "\n")
    end

    it "replaces the last end of line with an end of line" do
      # Kakoune regression 0-replace-last-eol-with-eol
      list = SelectionList.new(Buffer.new("\n\n"), sel(1, 0))
      list.paste(["\n"], PasteMode::Replace)
      text_of(list.buffer).should eq("\n\n")
    end

    it "replaces with empty strings" do
      # Kakoune regression 3275-crash-on-replace-at-buffer-start
      list = marked_list("foo\n")
      list.paste([""], PasteMode::Replace)
      text_of(list.buffer).should eq("oo\n")
    end

    it "pastes empty strings" do
      # Kakoune regression 4844-crash-on-empty-paste
      list = SelectionList.new(Buffer.new("\n\n"), [sel(0, 0), sel(1, 0)])
      list.paste([""])
      list.paste([""])
      text_of(list.buffer).should eq("\n\n")
    end

    it "pastes split selections back" do
      # Kakoune tests normal/paste-before-multiple-selections and regression 1053-crash-on-deletion-and-paste
      before = SelectionList.new(Buffer.new("foobar\n"), [sel(0, 0), sel(0, 2), sel(0, 3, 0, 6)])
      register = before.contents
      before.erase
      before.paste(register, PasteMode::Insert)
      text_of(before.buffer).should eq("foobar\n\n")

      after = SelectionList.new(Buffer.new("foobar\n"), [sel(0, 0), sel(0, 2), sel(0, 3, 0, 6)])
      after.erase
      after.paste(register)
      text_of(after.buffer).should eq("of\no\nbar\n")
    end

    it "does nothing without strings" do
      list = SelectionList.new(Buffer.new("abc\n"), sel(0, 1))
      list.paste([] of String)
      text_of(list.buffer).should eq("abc\n")
    end
  end

  describe "#paste_all" do
    it "pastes all strings after each selection" do
      # Kakoune test normal/paste-all-after
      list = marked_list("-%(foo)-%(bar)-%(baz)-\n")
      list.paste_all(list.contents)
      text_of(list.buffer).should eq("-foofoobarbaz-barfoobarbaz-bazfoobarbaz-\n")
      list.size.should eq(9)
      list.main_index.should eq(8)
    end

    it "pastes all strings before each selection" do
      # Kakoune test normal/paste-all-before
      list = marked_list("-%(foo)-%(bar)-%(baz)-\n")
      list.paste_all(list.contents, PasteMode::Insert)
      text_of(list.buffer).should eq("-foobarbazfoo-foobarbazbar-foobarbazbaz-\n")
    end

    it "replaces each selection with all strings" do
      # Kakoune test normal/paste-all-replace
      list = marked_list("-%(foo)-%(bar)-%(baz)-\n")
      list.paste_all(list.contents, PasteMode::Replace)
      text_of(list.buffer).should eq("-foobarbaz-foobarbaz-foobarbaz-\n")
    end

    it "pastes strings not ending in an end of line inline" do
      # Kakoune test normal/paste-all-before-missing-newline
      list = marked_list("%(a)b%(c)\n")
      list.paste_all(["\n", "\nd"], PasteMode::Insert)
      text_of(list.buffer).should eq("\n\ndab\n\ndc\n")
    end

    it "pastes whole lines below" do
      # Kakoune test normal/concat-paste-line
      list = SelectionList.new(Buffer.new("line\n"), sel(0, 0, 0, 4))
      list.paste_all(list.contents)
      text_of(list.buffer).should eq("line\nline\n")
      list.describe.should eq("2.1,2.5")
    end

    it "selects each pasted string" do
      list = SelectionList.new(Buffer.new("x\n"), sel(0, 0))
      list.paste_all(["ab", "", "c"])
      text_of(list.buffer).should eq("xabc\n")
      list.to_a.should eq([sel(0, 1, 0, 2), sel(0, 3)])
      list.main_index.should eq(1)
    end

    it "rejects having nothing to paste" do
      # Kakoune regression 4414-crash-on-paste-all
      list = SelectionList.new(Buffer.new("x\n"), sel(0, 0))
      expect_raises(ArgumentError, "nothing to paste") { list.paste_all([] of String) }
      expect_raises(ArgumentError, "nothing to paste") { list.paste_all([""]) }
    end
  end
end
