require "../spec_helper"

describe SelectionList do
  describe ".new" do
    it "holds one selection" do
      buffer = Buffer.new("abc\n")
      list = SelectionList.new(buffer, sel(0, 1))
      list.to_a.should eq([sel(0, 1)])
      list.main.should eq(sel(0, 1))
      list.main_index.should eq(0)
      list.buffer.should be(buffer)
      list.timestamp.should eq(buffer.timestamp)
    end

    it "sorts the selections and keeps the main one" do
      list = SelectionList.new(Buffer.new("abcdef\n"), [sel(0, 4), sel(0, 0), sel(0, 2)], main_index: 0)
      list.to_a.should eq([sel(0, 0), sel(0, 2), sel(0, 4)])
      list.main_index.should eq(2)
      list.main.should eq(sel(0, 4))
    end

    it "makes the last selection main by default" do
      list = SelectionList.new(Buffer.new("abcdef\n"), [sel(0, 4), sel(0, 0)])
      list.main.should eq(sel(0, 0))
      list.main_index.should eq(0)
    end

    it "places the main selection among selections with the same start" do
      buffer = Buffer.new("abcdef\n")
      list = SelectionList.new(buffer, [sel(0, 0, 0, 3), sel(0, 0, 0, 1)], main_index: 0)
      list.to_a.should eq([sel(0, 0, 0, 1), sel(0, 0, 0, 3)])
      list.main_index.should eq(1)
      SelectionList.new(buffer, [sel(0, 1), sel(0, 1)], main_index: 0).main_index.should eq(0)
      SelectionList.new(buffer, [sel(0, 1), sel(0, 1)], main_index: 1).main_index.should eq(1)
    end

    it "keeps overlapping selections" do
      list = SelectionList.new(Buffer.new("abcdef\n"), [sel(0, 0, 0, 2), sel(0, 1, 0, 3)])
      list.size.should eq(2)
    end

    it "copies the given selections" do
      selections = [sel(0, 0)]
      list = SelectionList.new(Buffer.new("abc\n"), selections)
      selections[0] = sel(0, 2)
      list.to_a.should eq([sel(0, 0)])
    end

    it "moves selections valid at an earlier timestamp" do
      buffer = Buffer.new("abc\n")
      timestamp = buffer.timestamp
      buffer.insert(Coord.new, "xy")
      list = SelectionList.new(buffer, [sel(0, 1)], timestamp: timestamp)
      list.to_a.should eq([sel(0, 3)])
      list.timestamp.should eq(buffer.timestamp)
    end

    it "merges selections that overlap after the later edits" do
      buffer = Buffer.new("abc\n")
      timestamp = buffer.timestamp
      buffer.erase(Coord.new(0, 1)...Coord.new(0, 2))
      list = SelectionList.new(buffer, [sel(0, 0, 0, 1), sel(0, 2)], timestamp: timestamp)
      list.to_a.should eq([sel(0, 0, 0, 1)])
    end

    it "rejects invalid input" do
      buffer = Buffer.new("abc\n")
      expect_raises(ArgumentError, "no selections") { SelectionList.new(buffer, [] of Selection) }
      expect_raises(IndexError, "invalid main selection index") { SelectionList.new(buffer, [sel(0, 0)], main_index: 1) }
      expect_raises(ArgumentError, "invalid timestamp '2'") { SelectionList.new(buffer, sel(0, 0), timestamp: 2) }
      expect_raises(ArgumentError, "outside the buffer") { SelectionList.new(buffer, sel(5, 0)) }
      expect_raises(ArgumentError, "outside the buffer") { SelectionList.new(buffer, sel(0, 0, 1, 0)) }
    end
  end

  describe "#update" do
    it "moves the selections through direct edits" do
      buffer = Buffer.new("abc\ndef\n")
      list = SelectionList.new(buffer, [sel(0, 1), sel(1, 2, 1, 0)])
      buffer.insert(Coord.new(0, 0), "x")
      list.timestamp.should_not eq(buffer.timestamp)
      list.update
      list.to_a.should eq([sel(0, 2), sel(1, 2, 1, 0)])
      list.timestamp.should eq(buffer.timestamp)
    end

    it "runs before every read" do
      buffer = Buffer.new("abc\ndef\n")
      list = SelectionList.new(buffer, [sel(0, 1), sel(1, 2, 1, 0)])
      buffer.insert(Coord.new(0, 0), "x")
      list.main.should eq(sel(1, 2, 1, 0))
      list.to_a.should eq([sel(0, 2), sel(1, 2, 1, 0)])
      buffer.erase(Coord.new(0, 0)..Coord.new(1, 2))
      list.size.should eq 1
      list.main_index.should eq 0
    end

    it "merges overlapping selections unless told not to" do
      buffer = Buffer.new("abcd\n")
      list = SelectionList.new(buffer, [sel(0, 0, 0, 1), sel(0, 2, 0, 3)])
      unmerged = list.dup
      buffer.erase(Coord.new(0, 1)...Coord.new(0, 3))
      unmerged.update(merge: false)
      unmerged.to_a.should eq([sel(0, 0, 0, 1), sel(0, 1)])
      list.update
      list.to_a.should eq([sel(0, 0, 0, 1)])
    end

    it "clamps selections into the buffer" do
      buffer = Buffer.new("abc\ndef\n")
      list = SelectionList.new(buffer, sel(1, 2))
      buffer.erase(Coord.new(1, 0)...Coord.new(2, 0))
      list.update
      list.main.should eq(sel(0, 3))
    end
  end

  describe "#main_index=" do
    it "changes the main selection" do
      list = SelectionList.new(Buffer.new("abc\n"), [sel(0, 0), sel(0, 2)])
      list.main_index = 0
      list.main.should eq(sel(0, 0))
      expect_raises(IndexError, "invalid main selection index") { list.main_index = 2 }
    end
  end

  describe "#set" do
    it "replaces and sorts the selections" do
      list = SelectionList.new(Buffer.new("abcdef\n"), sel(0, 0))
      list.set([sel(0, 4), sel(0, 1), sel(0, 1, 0, 2)], 0)
      list.to_a.should eq([sel(0, 1), sel(0, 1, 0, 2), sel(0, 4)])
      list.main.should eq(sel(0, 4))
    end

    it "leaves the list unchanged on invalid input" do
      list = SelectionList.new(Buffer.new("abc\n"), sel(0, 1))
      expect_raises(ArgumentError, "no selections") { list.set([] of Selection) }
      expect_raises(IndexError) { list.set([sel(0, 0)], 3) }
      expect_raises(ArgumentError, "outside the buffer") { list.set([sel(0, 0), sel(3, 0)]) }
      list.to_a.should eq([sel(0, 1)])
    end
  end

  describe "#map!" do
    it "replaces each selection and merges the results" do
      buffer = Buffer.new("abcdefgh\n")
      list = SelectionList.new(buffer, [sel(0, 0), sel(0, 2), sel(0, 6)], main_index: 1)
      list.map! { |s| Selection.new(s.anchor, buffer.advance(s.cursor, 2)) }
      list.to_a.should eq([sel(0, 0, 0, 4), sel(0, 6, 0, 8)])
      list.main_index.should eq(0)
    end

    it "leaves the list unchanged when a result is outside the buffer" do
      list = SelectionList.new(Buffer.new("abc\n"), sel(0, 1))
      expect_raises(ArgumentError) { list.map! { sel(9, 0) } }
      list.to_a.should eq([sel(0, 1)])
    end
  end

  describe "#delete_at" do
    it "keeps the main selection" do
      list = SelectionList.new(Buffer.new("abcdef\n"), [sel(0, 0), sel(0, 2), sel(0, 4)], main_index: 1)
      list.delete_at(0).should eq(sel(0, 0))
      list.main.should eq(sel(0, 2))
    end

    it "makes the next selection main when removing the main one" do
      list = SelectionList.new(Buffer.new("abcdef\n"), [sel(0, 0), sel(0, 2), sel(0, 4)], main_index: 1)
      list.delete_at(1)
      list.main.should eq(sel(0, 4))
      list.delete_at(1)
      list.main.should eq(sel(0, 0))
    end

    it "rejects removing the only or a missing selection" do
      list = SelectionList.new(Buffer.new("abc\n"), sel(0, 0))
      expect_raises(IndexError) { list.delete_at(1) }
      expect_raises(NoSelectionsError, "no selections remaining") { list.delete_at(0) }
    end
  end

  describe "#merge_overlapping" do
    it "merges selections sharing a character" do
      list = SelectionList.new(Buffer.new("abcdef\n"), [sel(0, 0, 0, 2), sel(0, 1, 0, 3), sel(0, 5)])
      list.merge_overlapping
      list.to_a.should eq([sel(0, 0, 0, 3), sel(0, 5)])
      list.main_index.should eq(1)
    end

    it "keeps the direction of the first selection" do
      list = SelectionList.new(Buffer.new("abcdef\n"), [sel(0, 2, 0, 0), sel(0, 1, 0, 3)])
      list.merge_overlapping
      list.to_a.should eq([sel(0, 3, 0, 0)])
      list.main_index.should eq(0)
    end
  end

  describe "#merge_consecutive" do
    it "merges selections that touch" do
      list = SelectionList.new(Buffer.new("abcdef\n"), [sel(0, 0, 0, 1), sel(0, 2, 0, 3), sel(0, 5)])
      list.merge_consecutive
      list.to_a.should eq([sel(0, 0, 0, 3), sel(0, 5)])
    end
  end

  describe "#edit_each" do
    it "moves each selection through the edits of the earlier ones" do
      buffer = Buffer.new("abc\n")
      list = SelectionList.new(buffer, [sel(0, 0), sel(0, 1), sel(0, 2)])
      seen = [] of Selection
      list.edit_each do |s, index|
        seen << s
        Selection.new(buffer.insert(s.cursor, index.to_s).begin)
      end
      text_of(buffer).should eq("0a1b2c\n")
      seen.should eq([sel(0, 0), sel(0, 2), sel(0, 4)])
      list.to_a.should eq([sel(0, 0), sel(0, 2), sel(0, 4)])
      list.timestamp.should eq(buffer.timestamp)
    end

    it "is current after appending edits of overlapping selections" do
      buffer = Buffer.new("abc\n")
      list = SelectionList.new(buffer, [sel(0, 0, 0, 1), sel(0, 1, 0, 2)])
      list.edit_each(may_append: true) do |s|
        buffer.insert(buffer.char_next(s.max), "-")
        s
      end
      text_of(buffer).should eq("ab-c-\n")
      list.timestamp.should eq(buffer.timestamp)
      list.update
      list.to_a.should eq([sel(0, 0, 0, 1), sel(0, 1, 0, 3)])
    end
  end

  describe "#contents" do
    it "returns the selected text" do
      marked_list("%(ab)c%(d)\n").contents.should eq(["ab", "d"])
    end
  end

  describe "#describe" do
    buffer = Buffer.new("é\tx\nyz\n")
    list = SelectionList.new(buffer, [sel(0, 0, 0, 3), sel(1, 0)], main_index: 1)

    it "counts bytes by default, starting at the main selection" do
      list.describe.should eq("2.1,2.1 1.1,1.4")
    end

    it "counts codepoints" do
      list.describe(column_type: ColumnType::Codepoint).should eq("2.1,2.1 1.1,1.3")
    end

    it "counts display columns" do
      list.describe(column_type: ColumnType::DisplayColumn).should eq("2.1,2.1 1.1,1.9")
      list.describe(column_type: ColumnType::DisplayColumn, tabstop: 4).should eq("2.1,2.1 1.1,1.5")
    end
  end

  describe ".parse" do
    buffer = Buffer.new("é\tx\nyz\n")

    it "reads descriptions in each column type" do
      list = SelectionList.parse(buffer, "2.1,2.1 1.1,1.4")
      list.to_a.should eq([sel(0, 0, 0, 3), sel(1, 0)])
      list.main.should eq(sel(1, 0))
      SelectionList.parse(buffer, "1.1,1.3", column_type: ColumnType::Codepoint).main.should eq(sel(0, 0, 0, 3))
      SelectionList.parse(buffer, "1.1,1.9", column_type: ColumnType::DisplayColumn).main.should eq(sel(0, 0, 0, 3))
      SelectionList.parse(buffer, "1.5,1.1", column_type: ColumnType::DisplayColumn, tabstop: 4).main.should eq(sel(0, 3, 0, 0))
    end

    it "round-trips descriptions" do
      list = SelectionList.new(buffer, [sel(0, 3, 0, 0), sel(1, 1)], main_index: 0)
      ColumnType.each do |column_type|
        description = list.describe(column_type: column_type)
        SelectionList.parse(buffer, description, column_type: column_type).should eq(list)
      end
    end

    it "uses the given main selection" do
      list = SelectionList.parse(buffer, ["1.1,1.1", "2.1,2.2"], main_index: 1)
      list.main.should eq(sel(1, 0, 1, 1))
    end

    it "merges overlapping selections" do
      SelectionList.parse(buffer, "2.1,2.2 2.2,2.3").to_a.should eq([sel(1, 0, 1, 2)])
    end

    it "clamps byte coordinates past the buffer" do
      # Kakoune regression 733-selection-list-from-string-not-valid
      foo = Buffer.new("foo\n")
      SelectionList.parse(foo, "100.100,100.200").describe.should eq("1.4,1.4")
    end

    it "moves descriptions valid at an earlier timestamp" do
      # Kakoune regression 2078-assert-on-restoring-invalid-selections
      edited = Buffer.new("\n")
      edited.insert(Coord.new(0, 0), "f")
      edited.insert(Coord.new(0, 1), "o")
      edited.insert(Coord.new(0, 2), "o")
      edited.insert(Coord.new(0, 3), "bar")
      SelectionList.parse(edited, "100.100,100.100", timestamp: 1).describe.should eq("1.7,1.7")
    end

    it "rejects malformed descriptions" do
      ["1.1", "1,1.1", "1.1,1", ""].each do |description|
        expect_raises(ArgumentError, "'#{description}' does not follow <line>.<column>,<line>.<column> format") do
          SelectionList.parse(buffer, [description])
        end
      end
      expect_raises(ArgumentError, "a is not a number") { SelectionList.parse(buffer, "a.1,1.1") }
      expect_raises(ArgumentError, "+2 is not a number") { SelectionList.parse(buffer, "1.1,1.+2") }
      expect_raises(ArgumentError, " is not a number") { SelectionList.parse(buffer, "1.,1.1") }
    end

    it "rejects coordinates the buffer lacks" do
      expect_raises(ArgumentError, "coordinate 0.1 does not exist in buffer") { SelectionList.parse(buffer, "0.1,1.1") }
      expect_raises(ArgumentError, "coordinate 1.5 does not exist in buffer") do
        SelectionList.parse(buffer, "1.5,1.5", column_type: ColumnType::Codepoint)
      end
      expect_raises(ArgumentError, "coordinate 3.1 does not exist in buffer") do
        SelectionList.parse(buffer, "3.1,3.1", column_type: ColumnType::DisplayColumn)
      end
      expect_raises(ArgumentError, "coordinate 1.11 does not exist in buffer") do
        SelectionList.parse(buffer, "1.11,1.1", column_type: ColumnType::DisplayColumn)
      end
    end

    it "rejects invalid timestamps, missing descriptions and main indices" do
      expect_raises(ArgumentError, "invalid timestamp '5'") { SelectionList.parse(buffer, "1.1,1.1", timestamp: 5) }
      edited = Buffer.new("abc\n")
      edited.insert(Coord.new, "x")
      expect_raises(ArgumentError, "invalid timestamp '0'") do
        SelectionList.parse(edited, "1.1,1.1", column_type: ColumnType::Codepoint, timestamp: 0)
      end
      expect_raises(ArgumentError, "empty selection description") { SelectionList.parse(buffer, "  ") }
      expect_raises(IndexError, "invalid main selection index") { SelectionList.parse(buffer, "1.1,1.1", main_index: 1) }
    end
  end

  describe "#dup" do
    it "returns an independent equal list" do
      buffer = Buffer.new("abc\n")
      list = SelectionList.new(buffer, [sel(0, 0), sel(0, 2)])
      copy = list.dup
      copy.should eq(list)
      copy.set([sel(0, 1)])
      list.to_a.should eq([sel(0, 0), sel(0, 2)])
      copy.should_not eq(list)
    end
  end

  it "differs from a list over another buffer" do
    SelectionList.new(Buffer.new("a\n"), sel(0, 0)).should_not eq(SelectionList.new(Buffer.new("a\n"), sel(0, 0)))
  end
end

describe "Buffer#modified_ranges" do
  it "is empty without changes" do
    buffer = Buffer.new("abc\n")
    buffer.modified_ranges(buffer.timestamp).should be_empty
  end

  it "covers inserted text" do
    buffer = Buffer.new("abc\n")
    timestamp = buffer.timestamp
    buffer.insert(Coord.new(0, 1), "xy")
    buffer.modified_ranges(timestamp).should eq([sel(0, 1, 0, 2)])
  end

  it "marks erased text" do
    buffer = Buffer.new("abc\n")
    timestamp = buffer.timestamp
    buffer.erase(Coord.new(0, 1)...Coord.new(0, 2))
    buffer.modified_ranges(timestamp).should eq([sel(0, 1)])
  end

  it "sorts changes made forward or backward" do
    forward = Buffer.new("abc\n")
    forward.insert(Coord.new(0, 0), "X")
    forward.insert(Coord.new(0, 4), "Y")
    backward = Buffer.new("abc\n")
    backward.insert(Coord.new(0, 3), "Y")
    backward.insert(Coord.new(0, 0), "X")
    text_of(forward).should eq("XabcY\n")
    text_of(backward).should eq("XabcY\n")
    forward.modified_ranges(1).should eq([sel(0, 0), sel(0, 4)])
    backward.modified_ranges(1).should eq([sel(0, 0), sel(0, 4)])
  end

  it "moves earlier ranges through later changes" do
    buffer = Buffer.new("abc\ndef\n")
    buffer.insert(Coord.new(1, 1), "XY")
    buffer.insert(Coord.new(0, 0), "\n")
    buffer.modified_ranges(1).should eq([sel(0, 0), sel(2, 1, 2, 2)])
  end

  it "merges touching ranges" do
    buffer = Buffer.new("abc\n")
    buffer.insert(Coord.new(0, 1), "X")
    buffer.insert(Coord.new(0, 2), "Y")
    buffer.modified_ranges(1).should eq([sel(0, 1, 0, 2)])
  end

  it "keeps ranges at the buffer end inside it" do
    buffer = Buffer.new("abc\n")
    buffer.insert(buffer.end_coord, "de\n")
    buffer.modified_ranges(1).should eq([sel(1, 0, 1, 1)])
  end
end
