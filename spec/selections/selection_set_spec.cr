require "../spec_helper"

private def all_lines(text : String, count : Int = 1) : SelectionList
  list = marked_list(text)
  list.select_all
  list.split_lines(count)
  list
end

private def pair(text : String, first : Selection, second : Selection) : {SelectionList, SelectionList}
  buffer = Buffer.new(text)
  {SelectionList.new(buffer, [first]), SelectionList.new(buffer, [second])}
end

describe SelectionList do
  describe "#copy_to_next_lines" do
    it "copies a selection below, making the last copy main" do
      list = marked_list("%(foo)\nbar\nbaz\n")
      list.copy_to_next_lines(2)
      list.contents.should eq ["foo", "bar", "baz"]
      list.main_index.should eq 2
    end

    it "copies a selection above" do
      list = marked_list("foo\nbar\n%(baz)\n")
      list.copy_to_next_lines(2, backward: true)
      list.contents.should eq ["foo", "bar", "baz"]
      list.main_index.should eq 0
    end

    it "copies multi-line selections a selection height apart" do
      list = marked_list("%(foo\nbar)\nbar\nbaz\nqux\nfoo\n")
      list.copy_to_next_lines(2)
      list.contents.should eq ["foo\nbar", "bar\nbaz", "qux\nfoo"]
    end

    it "skips lines that are too short" do
      list = marked_list("foo%(b)ar\nx\nfoobaz\n")
      list.copy_to_next_lines
      list.contents.should eq ["b", "b"]
      list.describe.should eq "3.4,3.4 1.4,1.4"
    end

    it "keeps display columns across tabs" do
      list = marked_list("abcd%(e)\n\tx\n")
      list.copy_to_next_lines(tabstop: 4)
      list.contents.should eq ["e", "x"]
    end

    it "stops at the buffer edge" do
      list = marked_list("%(foo)\nbar\n")
      list.copy_to_next_lines(5)
      list.contents.should eq ["foo", "bar"]
    end

    it "merges copies that overlap" do
      list = marked_list("%(foo)\n%(bar)\n")
      list.copy_to_next_lines
      list.size.should eq 2
    end
  end

  describe "#duplicate" do
    it "repeats each selection" do
      list = marked_list("%(f) %(b) %(t)\n")
      list.duplicate
      list.size.should eq 6
      list.main_index.should eq 5
    end

    it "does not repeat selections that are already duplicated" do
      list = marked_list("%(f) %(b) %(t)\n")
      list.duplicate
      list.duplicate
      list.size.should eq 9
      list.insert("o")
      text_of(list.buffer).should eq "ooof ooob ooot\n"
    end

    it "repeats a selection *count* times" do
      list = marked_list("%(f)\n")
      list.duplicate(3)
      list.size.should eq 3
    end

    it "does not crash replacing duplicated cursors at the end" do
      list = marked_list("\n")
      list.add_empty_lines(above: true)
      list.duplicate
      list.replace_chars('c')
      text_of(list.buffer).should eq "\nc\n"
    end
  end

  describe "#split_lines" do
    it "splits on line ends" do
      all_lines("foo\nbar\n").contents.should eq ["foo\n", "bar\n"]
    end

    it "splits every *count* lines" do
      all_lines("line 1\nline 2\nline 3\nline 4\nline 5\n", 2).contents
        .should eq ["line 1\nline 2\n", "line 3\nline 4\n", "line 5\n"]
    end

    it "keeps single-line selections" do
      list = marked_list("%(foo) bar\n")
      list.split_lines
      list.contents.should eq ["foo"]
    end

    it "keeps the direction" do
      list = SelectionList.new(Buffer.new("foo\nbar\n"), sel(1, 2, 0, 1))
      list.split_lines
      list.describe.should eq "2.3,2.1 1.4,1.2"
    end
  end

  describe "#select_boundaries" do
    it "selects the first and last characters" do
      list = marked_list("%(foo) %(b)\n")
      list.select_boundaries
      list.contents.should eq ["f", "o", "b"]
    end
  end

  describe "#trim" do
    it "removes leading and trailing blanks" do
      list = all_lines("line 1\n  line 2\n    line 3\n")
      list.trim
      list.contents.should eq ["line 1", "line 2", "line 3"]
      list.rotate_contents
      text_of(list.buffer).should eq "line 3\n  line 1\n    line 2\n"
    end

    it "drops blank selections" do
      list = all_lines(" foo \n\n    \nbar \n")
      list.trim
      list.contents.should eq ["foo", "bar"]
      list.main_index.should eq 1
    end

    it "keeps the direction" do
      list = SelectionList.new(Buffer.new(" foo \n"), sel(0, 4, 0, 0))
      list.trim
      list.describe.should eq "1.4,1.2"
    end

    it "raises when every selection is blank" do
      list = all_lines("  \n\n")
      expect_raises(NoSelectionsError, "no selections remaining") { list.trim }
      list.size.should eq 2
    end
  end

  describe "#keep_only" do
    it "keeps the main selection" do
      list = marked_list("%(a) %(b) %(c)\n")
      list.main_index = 1
      list.keep_only
      list.contents.should eq ["b"]
      list.main_index.should eq 0
    end

    it "keeps the selection at *index*" do
      list = marked_list("%(a) %(b) %(c)\n")
      list.keep_only(0)
      list.contents.should eq ["a"]
    end

    it "raises on an invalid index" do
      list = marked_list("%(a)\n")
      expect_raises(IndexError, "invalid selection index: 3") { list.keep_only(3) }
    end
  end

  describe "#collapse" do
    it "reduces selections to their cursors" do
      list = marked_list("%(foo)\n")
      list.collapse
      list.contents.should eq ["o"]
    end

    it "keeps captures" do
      list = SelectionList.new(Buffer.new("foo\n"), Selection.new(Coord.new, Coord.new(0, 2), captures: ["foo"]))
      list.collapse
      list.main.captures.to_a.should eq ["foo"]
    end
  end

  describe "#flip" do
    it "swaps anchor and cursor" do
      list = marked_list("%(foo)\n")
      list.flip
      list.describe.should eq "1.3,1.1"
    end
  end

  describe "#ensure_forward" do
    it "puts each cursor at the end" do
      list = SelectionList.new(Buffer.new("foo\n"), sel(0, 2, 0, 0))
      list.ensure_forward
      list.describe.should eq "1.1,1.3"
    end
  end

  describe "#select_all" do
    it "selects the whole buffer" do
      list = marked_list("f%(o)o\nbar\n")
      list.select_all
      list.contents.should eq ["foo\nbar\n"]
      list.main.cursor_and_target.target.should eq MAX_COLUMN
    end
  end

  describe "#search_pattern" do
    it "escapes the selected text" do
      list = marked_list("%(a.b*)\n")
      list.search_pattern.should eq "a\\.b\\*"
    end

    it "adds word boundaries around words" do
      list = marked_list("%(foo) %(bar.)\n")
      list.search_pattern(word_boundaries: true).should eq "\\bfoo\\b|\\bbar\\."
    end

    it "joins distinct texts" do
      list = marked_list("%(foo) %(bar) %(foo)\n")
      list.search_pattern.should eq "foo|bar"
    end

    it "builds a pattern that finds the selection" do
      list = marked_list("%(foo) foobar foo\n")
      pattern = Pattern.new(list.search_pattern(word_boundaries: true))
      list.search(pattern)
      list.describe.should eq "1.12,1.14"
    end
  end

  describe "#combine" do
    it "appends the other selections" do
      list = marked_list("%(a) b %(c)\n")
      other = SelectionList.new(list.buffer, [sel(0, 2), sel(0, 4)], main_index: 0)
      list.combine(other, CombineMode::Append)
      list.contents.should eq ["a", "b", "c"]
      list.main_index.should eq 1
    end

    it "merges overlapping appended selections" do
      list = marked_list("%(foo)\n")
      list.combine(SelectionList.new(list.buffer, sel(0, 1)), CombineMode::Append)
      list.contents.should eq ["foo"]
    end

    it "takes the union" do
      list, other = pair("foo bar\n", sel(0, 0, 0, 2), sel(0, 4, 0, 6))
      list.combine(other, CombineMode::Union)
      list.contents.should eq ["foo bar"]
    end

    it "takes the intersection" do
      list, other = pair("foo bar\n", sel(0, 0, 0, 4), sel(0, 2, 0, 6))
      list.combine(other, CombineMode::Intersect)
      list.contents.should eq ["o b"]
    end

    it "picks by cursor" do
      list, other = pair("foo bar\n", sel(0, 0, 0, 4), sel(0, 6, 0, 2))
      list.combine(other, CombineMode::LeftmostCursor)
      list.describe.should eq "1.7,1.3"
      list, other = pair("foo bar\n", sel(0, 0, 0, 4), sel(0, 6, 0, 2))
      list.combine(other, CombineMode::RightmostCursor)
      list.describe.should eq "1.1,1.5"
    end

    it "picks by length in characters" do
      list, other = pair("éé ab\n", sel(0, 0, 0, 2), sel(0, 5, 0, 7))
      list.combine(other, CombineMode::Longest)
      list.contents.should eq ["ab\n"]
      list, other = pair("éé ab\n", sel(0, 0, 0, 2), sel(0, 5, 0, 7))
      list.combine(other, CombineMode::Shortest)
      list.contents.should eq ["éé"]
    end

    it "keeps the main index of the other list" do
      buffer = Buffer.new("a b\n")
      list = SelectionList.new(buffer, [sel(0, 0), sel(0, 2)])
      other = SelectionList.new(buffer, [sel(0, 0), sel(0, 2)], main_index: 0)
      list.combine(other, CombineMode::Union)
      list.main_index.should eq 0
    end

    it "raises on lists of other sizes" do
      list = marked_list("%(a) %(b)\n")
      other = SelectionList.new(list.buffer, sel(0, 0))
      expect_raises(ArgumentError, "the two selection lists don't have the same number of elements (2 vs 1)") do
        list.combine(other, CombineMode::Union)
      end
    end

    it "raises on lists of other buffers" do
      list = marked_list("%(a)\n")
      other = marked_list("%(a)\n")
      expect_raises(ArgumentError, "cannot combine selections from different buffers") do
        list.combine(other, CombineMode::Append)
      end
    end
  end
end
