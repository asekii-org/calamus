require "../spec_helper"

private def line_list(text : String) : SelectionList
  buffer = Buffer.new(text)
  selections = Array.new(buffer.line_count.to_i) { |line| Selection.new(Coord.new(line), buffer.char_prev(Coord.new(line + 1))) }
  SelectionList.new(buffer, selections)
end

private def all_list(text : String) : SelectionList
  buffer = Buffer.new(text)
  SelectionList.new(buffer, Selection.new(Coord.new, buffer.back_coord))
end

describe SelectionList do
  describe "#replace_chars" do
    it "replaces each character" do
      list = marked_list("a\n")
      list.replace_chars('b')
      text_of(list.buffer).should eq "b\n"
    end

    it "counts characters, not bytes" do
      list = marked_list("%(é€)x\n")
      list.replace_chars('z')
      text_of(list.buffer).should eq "zzx\n"
      list.contents.should eq ["zz"]
    end

    it "merges duplicate selections first" do
      buffer = Buffer.new("\n\n")
      list = SelectionList.new(buffer, [sel(1, 0), sel(1, 0)])
      list.replace_chars('c')
      text_of(buffer).should eq "\nc\n"
    end
  end

  describe "#downcase" do
    it "lowercases the selections" do
      list = marked_list("%(FOO)\n")
      list.downcase
      list.contents.should eq ["foo"]
    end
  end

  describe "#upcase" do
    it "uppercases the selections" do
      list = marked_list("%(foo)\n")
      list.upcase
      list.contents.should eq ["FOO"]
    end

    it "handles non-ASCII text" do
      list = marked_list("%(éa)\n")
      list.upcase
      list.contents.should eq ["ÉA"]
    end
  end

  describe "#swap_case" do
    it "swaps the case of each character" do
      list = marked_list("%(foo BAR)\n")
      list.swap_case
      list.contents.should eq ["FOO bar"]
    end
  end

  describe "#join_lines" do
    it "drops non-ASCII leading blanks" do
      list = marked_list("%(foo)\n\u3000bar\n")
      list.join_lines
      text_of(list.buffer).should eq "foo bar\n"
    end

    it "joins a line with the next, dropping leading blanks" do
      list = marked_list("%(foo)\n   bar\n")
      list.join_lines
      text_of(list.buffer).should eq "foo bar\n"
      list.contents.should eq ["foo"]
    end

    it "selects the spaces when asked" do
      list = marked_list("%(foo)\n   bar\n")
      list.join_lines(select_spaces: true)
      list.contents.should eq [" "]
    end

    it "joins the lines of a multi-line selection" do
      list = marked_list("%(a\nb\n)c\n")
      list.join_lines
      text_of(list.buffer).should eq "a b\nc\n"
    end

    it "joins once for selections on the same line" do
      buffer = Buffer.new("ab\nac\n")
      list = SelectionList.new(buffer, [sel(0, 0), sel(0, 2), sel(1, 0), sel(1, 2)])
      list.join_lines
      text_of(buffer).should eq "ab ac\n"
    end

    it "does nothing on the last line" do
      list = marked_list("foo\n%(bar)\n")
      list.join_lines
      text_of(list.buffer).should eq "foo\nbar\n"
    end
  end

  describe "#indent" do
    it "indents non-empty lines" do
      list = all_list("foo\n\nbar\n")
      list.indent
      text_of(list.buffer).should eq "    foo\n\n    bar\n"
    end

    it "indents empty lines when asked" do
      list = all_list("foo\n\n")
      list.indent(empty_lines: true)
      text_of(list.buffer).should eq "    foo\n    \n"
    end

    it "indents with tabs when the width is zero" do
      list = marked_list("%(foo)\n")
      list.indent(2, width: 0)
      text_of(list.buffer).should eq "\t\tfoo\n"
      list.contents.should eq ["foo"]
    end

    it "indents each line once" do
      list = marked_list("%(f)%(o)o\n")
      list.indent
      text_of(list.buffer).should eq "    foo\n"
    end
  end

  describe "#deindent" do
    it "removes one level" do
      list = marked_list("    foo\n")
      list.deindent
      text_of(list.buffer).should eq "foo\n"
    end

    it "keeps the selection on its text" do
      list = marked_list("        %(foo)\n")
      list.deindent
      text_of(list.buffer).should eq "    foo\n"
      list.contents.should eq ["foo"]
    end

    it "counts tabs up to the tabstop" do
      list = marked_list("\tfoo\n")
      list.deindent
      text_of(list.buffer).should eq "foo\n"
    end

    it "removes partial indentation" do
      list = marked_list("  foo\n")
      list.deindent
      text_of(list.buffer).should eq "foo\n"
    end

    it "keeps partial indentation unless asked" do
      list = marked_list("  foo\n")
      list.deindent(partial: false)
      text_of(list.buffer).should eq "  foo\n"
    end

    it "removes several levels" do
      list = marked_list("          foo\n")
      list.deindent(2)
      text_of(list.buffer).should eq "  foo\n"
    end
  end

  describe "#rotate_main" do
    it "makes the next selection main" do
      list = marked_list("%(foo) %(bar) %(baz)\n")
      list.rotate_main
      list.main_index.should eq 0
      list.main.should eq list[0]
    end

    it "rotates backward" do
      list = marked_list("%(foo) %(bar) %(baz)\n")
      list.rotate_main(backward: true)
      list.main_index.should eq 1
    end

    it "rotates by a count" do
      list = marked_list("%(foo) %(bar) %(baz)\n")
      list.rotate_main(4, backward: true)
      list.main_index.should eq 1
    end
  end

  describe "#rotate_contents" do
    it "moves each text to the next selection" do
      list = marked_list("%(foo) %(bar) %(baz)\n")
      list.rotate_contents
      text_of(list.buffer).should eq "baz foo bar\n"
    end

    it "keeps the main selection on its text" do
      list = marked_list("%(foo) %(bar) %(baz)\n")
      list.rotate_contents
      list.main_index.should eq 0
      list.contents[list.main_index].should eq "baz"
    end

    it "rotates backward" do
      list = marked_list("%(foo) %(bar) %(baz)\n")
      list.rotate_contents(backward: true)
      text_of(list.buffer).should eq "bar baz foo\n"
    end

    it "rotates within groups" do
      list = marked_list("%(foo) %(bar) %(baz)\n")
      list.rotate_contents(2)
      text_of(list.buffer).should eq "bar foo baz\n"
    end

    it "rotates whole lines at the buffer end" do
      list = line_list("foo\nbar\nbaz\n")
      list.rotate_contents
      list.rotate_contents
      text_of(list.buffer).should eq "bar\nbaz\nfoo\n"
    end
  end

  describe "#align" do
    it "aligns the cursors with spaces" do
      list = marked_list("a %(a)\nbb %(b)b\nccc %(c)cc\n")
      list.align
      text_of(list.buffer).should eq "a   a\nbb  bb\nccc ccc\n"
    end

    it "aligns with tabs" do
      list = marked_list("\t\t\t\tif (%(v)alid)\n\t\t\t\t%(x)\n")
      list.align(tabstop: 4, tabs: true)
      text_of(list.buffer).should eq "\t\t\t\tif (valid)\n\t\t\t\t\tx\n"
    end

    it "aligns several columns" do
      list = marked_list("%(a) %(b)\n%(cc) %(d)\n")
      list.align
      text_of(list.buffer).should eq " a b\ncc d\n"
    end

    it "rejects multi-line selections" do
      list = marked_list("%(a\nb)\n")
      expect_raises(ArgumentError, "align cannot work with multi line selections") { list.align }
      text_of(list.buffer).should eq "a\nb\n"
    end
  end

  describe "#copy_indent" do
    it "copies the indentation of the main selection" do
      buffer = Buffer.new("    foo\nbar\n\t baz\n")
      list = SelectionList.new(buffer, [sel(0, 4), sel(1, 0, 2, 2)], main_index: 0)
      list.copy_indent
      text_of(buffer).should eq "    foo\n    bar\n    baz\n"
    end

    it "copies from the given selection" do
      buffer = Buffer.new("  foo\nbar\n")
      list = SelectionList.new(buffer, [sel(0, 2), sel(1, 0)])
      list.copy_indent(0)
      text_of(buffer).should eq "  foo\n  bar\n"
    end

    it "rejects an invalid index" do
      list = marked_list("foo\n")
      expect_raises(IndexError, "invalid selection index") { list.copy_indent(1) }
    end
  end

  describe "#tabs_to_spaces" do
    it "converts tabs to spaces" do
      list = all_list("void main()\n{\n\tfoo();\n}\n")
      list.tabs_to_spaces
      text_of(list.buffer).should eq "void main()\n{\n        foo();\n}\n"
    end

    it "uses the given width" do
      list = all_list("\tx\n")
      list.tabs_to_spaces(width: 4)
      text_of(list.buffer).should eq "    x\n"
    end

    it "reaches the next multiple of the width" do
      list = all_list("ab\tx\n")
      list.tabs_to_spaces(width: 4)
      text_of(list.buffer).should eq "ab  x\n"
    end
  end

  describe "#spaces_to_tabs" do
    it "converts spaces to tabs" do
      list = all_list("void main()\n{\n        foo();\n}\n")
      list.spaces_to_tabs
      text_of(list.buffer).should eq "void main()\n{\n\tfoo();\n}\n"
    end

    it "keeps spaces that do not reach a tab stop" do
      buffer = Buffer.new("    hello\n")
      list = SelectionList.new(buffer, sel(0, 2))
      list.spaces_to_tabs
      text_of(buffer).should eq "    hello\n"
    end

    it "converts spaces before a tab" do
      list = all_list("ab  \tx\n")
      list.spaces_to_tabs(width: 8)
      text_of(list.buffer).should eq "ab\tx\n"
    end
  end

  describe "#add_empty_lines" do
    it "adds lines below" do
      list = marked_list("%(a)\nb\n")
      list.add_empty_lines
      text_of(list.buffer).should eq "a\n\nb\n"
      list.contents.should eq ["a"]
    end

    it "adds lines above" do
      list = marked_list("%(a)\nb\n")
      list.add_empty_lines(above: true)
      text_of(list.buffer).should eq "\na\nb\n"
      list.contents.should eq ["a"]
    end

    it "adds a count of lines for each selection" do
      list = marked_list("%(a)\n%(b)\n")
      list.add_empty_lines(2)
      text_of(list.buffer).should eq "a\n\n\nb\n\n\n"
      list.contents.should eq ["a", "b"]
    end
  end
end
