require "./spec_helper"

describe Buffer do
  it "passes Kakoune's test_buffer" do
    buffer = kakoune_buffer
    buffer.begin.value.should eq 'a'.ord

    pos = buffer.begin + 6
    pos.coord.should eq Coord.new(0, 6)
    pos = pos.succ
    pos.coord.should eq Coord.new(1, 0)
    pos = pos.pred
    pos.coord.should eq Coord.new(0, 6)
    pos += 1
    pos.coord.should eq Coord.new(1, 0)

    buffer.insert(pos.coord, "tchou kanaky\n")
    buffer.line_count.should eq 5
    (buffer.end - 9).value.should eq '?'.ord
    buffer.string(Coord.new(4, 1)...buffer.next(Coord.new(4, 5))).should eq "youpi"

    pos = (buffer.end - 1).coord
    buffer.insert(pos, "tchou")
    buffer.string(pos...buffer.end_coord).should eq "tchou\n"

    pos = (buffer.end - 1).coord
    buffer.insert(buffer.end_coord, "kanaky\n")
    buffer.string(buffer.next(pos)...buffer.end_coord).should eq "kanaky\n"

    buffer.commit_undo_group
    buffer.erase(buffer.next(pos)...buffer.end_coord)
    buffer.insert(buffer.end_coord, "mutch\n")
    buffer.commit_undo_group
    buffer.undo
    buffer.string(buffer.advance(buffer.end_coord, -7)...buffer.end_coord).should eq "kanaky\n"
    buffer.redo
    buffer.string(buffer.advance(buffer.end_coord, -6)...buffer.end_coord).should eq "mutch\n"
  end

  describe ".new" do
    it "splits text after each newline and ends it with one" do
      lines_of(Buffer.new("a\nb")).should eq ["a\n", "b\n"]
      lines_of(Buffer.new("a\n\n")).should eq ["a\n", "\n"]
      lines_of(Buffer.new("")).should eq ["\n"]
    end

    it "takes lines" do
      lines_of(Buffer.new(["a\n", "b\n"])).should eq ["a\n", "b\n"]
      lines_of(Buffer.new([] of String)).should eq ["\n"]
    end

    it "rejects malformed lines" do
      expect_raises(ArgumentError) { Buffer.new(["a"]) }
      expect_raises(ArgumentError) { Buffer.new(["a\nb\n"]) }
      expect_raises(ArgumentError) { Buffer.new([""]) }
    end
  end

  describe "coordinates" do
    buffer = Buffer.new("ab\ncé\n")

    it "knows the end and the last byte" do
      buffer.end_coord.should eq Coord.new(2)
      buffer.back_coord.should eq Coord.new(1, 3)
      buffer.end?(Coord.new(2)).should be_true
      buffer.end?(Coord.new(1, 3)).should be_false
    end

    it "validates coordinates" do
      buffer.valid?(Coord.new(0, 2)).should be_true
      buffer.valid?(Coord.new(0, 3)).should be_false
      buffer.valid?(Coord.new(2)).should be_true
      buffer.valid?(Coord.new(2, 1)).should be_false
      buffer.valid?(Coord.new(-1)).should be_false
    end

    it "steps by bytes" do
      buffer.next(Coord.new(0, 1)).should eq Coord.new(0, 2)
      buffer.next(Coord.new(0, 2)).should eq Coord.new(1)
      buffer.prev(Coord.new(1)).should eq Coord.new(0, 2)
      buffer.prev(Coord.new(1, 2)).should eq Coord.new(1, 1)
    end

    it "steps by characters" do
      buffer.char_next(Coord.new(1, 1)).should eq Coord.new(1, 3)
      buffer.char_prev(Coord.new(1, 3)).should eq Coord.new(1, 1)
      buffer.char_prev(Coord.new(1)).should eq Coord.new(0, 2)
      buffer.offset_coord(Coord.new(1), CharCount.new(2)).should eq Coord.new(1, 3)
      buffer.offset_coord(Coord.new(1, 3), CharCount.new(-2)).should eq Coord.new(1)
    end

    it "advances and measures by bytes" do
      buffer.advance(Coord.new(0, 1), 3).should eq Coord.new(1, 1)
      buffer.advance(Coord.new(1, 1), -3).should eq Coord.new(0, 1)
      buffer.advance(Coord.new(1, 1), 100).should eq buffer.end_coord
      buffer.advance(Coord.new(1, 1), -100).should eq Coord.new
      buffer.distance(Coord.new(0, 1), Coord.new(1, 1)).should eq ByteCount.new(3)
      buffer.distance(Coord.new(1, 1), Coord.new(0, 1)).should eq ByteCount.new(-3)
    end

    it "clamps to a byte of the buffer" do
      buffer.clamp(Coord.new(0, 9)).should eq Coord.new(0, 2)
      buffer.clamp(Coord.new(5)).should eq buffer.back_coord
    end
  end

  describe "#string" do
    buffer = Buffer.new("aé\nbc\n")

    it "reads exclusive ranges" do
      buffer.string(Coord.new(0, 1)...Coord.new(1, 1)).should eq "é\nb"
      buffer.string(Coord.new...buffer.end_coord).should eq "aé\nbc\n"
    end

    it "reads inclusive ranges up to the end of the last character" do
      buffer.string(Coord.new..Coord.new(0, 1)).should eq "aé"
    end

    it "reads empty and backward ranges as empty" do
      buffer.string(Coord.new(1)...Coord.new(1)).should eq ""
      buffer.string(Coord.new(1)...Coord.new(0)).should eq ""
    end
  end

  describe "#insert" do
    it "inserts within a line" do
      buffer = Buffer.new("ad\n")
      buffer.insert(Coord.new(0, 1), "bc").should eq Coord.new(0, 1)...Coord.new(0, 3)
      buffer.to_s.should eq "abcd\n"
    end

    it "inserts lines" do
      buffer = Buffer.new("ad\n")
      buffer.insert(Coord.new(0, 1), "b\nc\nx").should eq Coord.new(0, 1)...Coord.new(2, 1)
      lines_of(buffer).should eq ["ab\n", "c\n", "xd\n"]
    end

    it "appends a newline at the end of the buffer" do
      buffer = Buffer.new("a\n")
      buffer.insert(buffer.end_coord, "b").should eq Coord.new(1)...Coord.new(2)
      lines_of(buffer).should eq ["a\n", "b\n"]
    end

    it "ignores empty text" do
      buffer = Buffer.new("a\n")
      buffer.insert(Coord.new, "").should eq Coord.new...Coord.new
      buffer.timestamp.should eq 1
    end
  end

  describe "#erase" do
    it "erases within and across lines" do
      buffer = Buffer.new("abc\ndef\n")
      buffer.erase(Coord.new(0, 1)...Coord.new(1, 1)).should eq Coord.new(0, 1)
      lines_of(buffer).should eq ["aef\n"]
    end

    it "erases inclusive ranges" do
      buffer = Buffer.new("abc\n")
      buffer.erase(Coord.new(0, 1)..Coord.new(0, 1))
      buffer.to_s.should eq "ac\n"
    end

    it "keeps the final newline" do
      buffer = Buffer.new("abc\ndef\n")
      buffer.erase(Coord.new(1, 1)...buffer.end_coord)
      lines_of(buffer).should eq ["abc\n", "d\n"]
      buffer.erase(Coord.new...buffer.end_coord)
      lines_of(buffer).should eq ["\n"]
    end

    it "erases whole last lines" do
      buffer = Buffer.new("abc\ndef\n")
      buffer.erase(Coord.new(1)...buffer.end_coord)
      lines_of(buffer).should eq ["abc\n"]
    end
  end

  describe "#replace" do
    it "replaces text" do
      buffer = Buffer.new("abc\n")
      buffer.replace(Coord.new(0, 1)...Coord.new(0, 2), "XY").should eq Coord.new(0, 1)...Coord.new(0, 3)
      buffer.to_s.should eq "aXYc\n"
    end

    it "records nothing when the text is unchanged" do
      buffer = Buffer.new("abc\n")
      buffer.replace(Coord.new(0, 1)...Coord.new(0, 2), "b")
      buffer.timestamp.should eq 1
      buffer.modified?.should be_false
    end

    it "replaces up to the end of the buffer" do
      buffer = Buffer.new("abc\ndef\n")
      buffer.replace(Coord.new(1)...buffer.end_coord, "xyz\n").should eq Coord.new(1)...buffer.end_coord
      lines_of(buffer).should eq ["abc\n", "xyz\n"]
    end
  end

  describe "#changes_since" do
    it "logs insertions and erasures" do
      buffer = Buffer.new("abc\n")
      timestamp = buffer.timestamp
      buffer.insert(Coord.new(0, 1), "x")
      buffer.erase(Coord.new(0, 2)...Coord.new(0, 3))
      changes = buffer.changes_since(timestamp)
      changes.size.should eq 2
      changes[0].insert?.should be_true
      changes[0].begin.should eq Coord.new(0, 1)
      changes[0].end.should eq Coord.new(0, 2)
      changes[1].erase?.should be_true
      changes[1].begin.should eq Coord.new(0, 2)
      changes[1].end.should eq Coord.new(0, 3)
      buffer.changes_since(buffer.timestamp).should be_empty
    end
  end

  describe "#read_only?" do
    it "rejects modifications" do
      buffer = Buffer.new("abc\n", read_only: true)
      expect_raises(ReadOnlyError, "buffer is read-only") { buffer.insert(Coord.new, "x") }
      expect_raises(ReadOnlyError) { buffer.erase(Coord.new...Coord.new(0, 1)) }
      expect_raises(ReadOnlyError) { buffer.undo }
    end
  end
end

describe BufferIterator do
  buffer = Buffer.new("ab\nc\n")

  it "walks bytes across lines" do
    it = buffer.begin
    bytes = [] of UInt8
    while it != buffer.end
      bytes << it.value
      it = it.succ
    end
    String.new(Slice.new(bytes.to_unsafe, bytes.size)).should eq "ab\nc\n"
  end

  {% if flag?(:textedit_checks) %}
    it "raises when used after a modification" do
      edited = Buffer.new("ab\n")
      it = edited.begin
      edited.insert(Coord.new, "x")
      expect_raises(StaleIteratorError) { it.value }
    end
  {% end %}

  it "walks back from the end" do
    buffer.end.pred.coord.should eq Coord.new(1, 1)
    buffer.iterator_at(Coord.new(1)).pred.coord.should eq Coord.new(0, 2)
  end

  it "jumps and measures" do
    (buffer.begin + 4).coord.should eq Coord.new(1, 1)
    (buffer.end - 5).coord.should eq Coord.new
    (buffer.end - buffer.begin).should eq 5
    buffer.begin[3].should eq 'c'.ord
    (buffer.begin < buffer.end).should be_true
  end
end
