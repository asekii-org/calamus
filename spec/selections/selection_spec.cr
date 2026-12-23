require "../spec_helper"

describe Selection do
  it "selects one character by default" do
    selection = Selection.new(Coord.new(1, 2))
    selection.anchor.should eq(Coord.new(1, 2))
    selection.cursor.should eq(Coord.new(1, 2))
  end

  it "orders its ends" do
    forward = sel(0, 1, 2, 3)
    backward = sel(2, 3, 0, 1)
    forward.min.should eq(Coord.new(0, 1))
    forward.max.should eq(Coord.new(2, 3))
    backward.min.should eq(Coord.new(0, 1))
    backward.max.should eq(Coord.new(2, 3))
    backward.to_range.should eq(Coord.new(0, 1)..Coord.new(2, 3))
  end

  it "detects shared characters" do
    sel(0, 0, 0, 2).overlaps?(sel(0, 2, 0, 4)).should be_true
    sel(0, 2, 0, 4).overlaps?(sel(0, 2, 0, 0)).should be_true
    sel(0, 0, 0, 1).overlaps?(sel(0, 2, 0, 3)).should be_false
    sel(0, 3, 0, 2).overlaps?(sel(0, 1, 0, 0)).should be_false
    sel(0, 0, 1, 0).overlaps?(sel(0, 5)).should be_true
  end

  it "keeps the cursor target unless given a plain coordinate" do
    selection = Selection.new(Coord.new, CoordAndTarget.new(Coord.new(1, 1), 4, 4))
    selection.cursor_and_target.target.should eq(4)
    selection.anchor = Coord.new(0, 1)
    selection.cursor_and_target.target.should eq(4)
    selection.cursor = Coord.new(2, 0)
    selection.cursor.should eq(Coord.new(2, 0))
    selection.cursor_and_target.target.should eq(-1)
  end

  it "compares by anchor and cursor" do
    sel(0, 1, 0, 2).should eq(sel(0, 1, 0, 2))
    sel(0, 1, 0, 2).should_not eq(sel(0, 2, 0, 1))
  end

  it "prints its ends" do
    sel(0, 1, 2, 3).to_s.should eq("Selection(#{Coord.new(0, 1)}, #{Coord.new(2, 3)})")
  end

  it "follows buffer edits" do
    buffer = Buffer.new("abc\ndef\n")
    ranges = [sel(1, 2, 1, 0)]
    timestamp = buffer.timestamp
    buffer.insert(Coord.new(1, 0), "xx")
    buffer.update_ranges(ranges, timestamp)
    ranges.should eq([sel(1, 4, 1, 2)])
  end
end
