require "../spec_helper"

describe "Buffer columns" do
  buffer = Buffer.new("\tx\n中a\nabcdef\nab\nabcdef\n")

  it "measures display columns" do
    buffer.column(Coord.new(0, 1), 4).should eq ColumnCount.new(4)
    buffer.column(Coord.new(0, 1), 8).should eq ColumnCount.new(8)
    buffer.column(Coord.new(1, 3), 4).should eq ColumnCount.new(2)
    buffer.column_length(1, 4).should eq ColumnCount.new(4)
  end

  it "finds the byte at a display column" do
    buffer.byte_at_column(DisplayCoord.new(0, 2), 4).should eq ByteCount.new(0)
    buffer.byte_at_column(DisplayCoord.new(0, 4), 4).should eq ByteCount.new(1)
    buffer.byte_at_column(DisplayCoord.new(1, 1), 4).should eq ByteCount.new(0)
    buffer.byte_at_column(DisplayCoord.new(1, 2), 4).should eq ByteCount.new(3)
    buffer.byte_at_column(DisplayCoord.new(1, 99), 4).should eq ByteCount.new(5)
  end

  it "measures ranges" do
    buffer.char_length(Coord.new(1)...Coord.new(1, 4)).should eq CharCount.new(2)
    buffer.column_length(Coord.new(1)...Coord.new(1, 4)).should eq ColumnCount.new(3)
  end

  it "moves vertically keeping the target column" do
    down = buffer.offset_coord(CoordAndTarget.new(2, 4), 1, 4)
    down.coord.should eq Coord.new(3, 1)
    down.target.should eq ColumnCount.new(4)
    down = buffer.offset_coord(down, 1, 4)
    down.coord.should eq Coord.new(4, 4)
    buffer.offset_coord(CoordAndTarget.new(4, 0), 10, 4).coord.should eq Coord.new(4, 0)
    buffer.offset_coord(CoordAndTarget.new(4, 0), -10, 4).coord.should eq Coord.new(0, 0)
  end

  it "reaches the end of line with the maximum target" do
    buffer.offset_coord(CoordAndTarget.new(Coord.new(2), MAX_COLUMN), 1, 4).coord.should eq Coord.new(3, 2)
  end

  it "finds line and word boundaries" do
    words = Buffer.new("ab cd\n")
    words.bol?(Coord.new).should be_true
    words.eol?(Coord.new(0, 5)).should be_true
    words.eol?(Coord.new(0, 4)).should be_false
    words.bow?(Coord.new).should be_true
    words.bow?(Coord.new(0, 3)).should be_true
    words.bow?(Coord.new(0, 1)).should be_false
    words.eow?(Coord.new(0, 2)).should be_true
    words.eow?(Coord.new(0, 1)).should be_false
  end
end
