require "../spec_helper"

describe Coord do
  it "orders by line, then column" do
    (Coord.new(1, 5) < Coord.new(2, 0)).should be_true
    (Coord.new(1, 5) > Coord.new(1, 4)).should be_true
    Coord.new(1).should eq Coord.new(1, 0)
  end

  it "adds and subtracts component-wise" do
    (Coord.new(1, 2) + Coord.new(3, 4)).should eq Coord.new(4, 6)
    (Coord.new(3, 4) - Coord.new(1, 2)).should eq Coord.new(2, 2)
  end

  it "copies with changes" do
    Coord.new(1, 2).copy_with(column: 7).should eq Coord.new(1, 7)
  end

  it "prints as {line, column}" do
    Coord.new(1, 2).to_s.should eq "{1, 2}"
  end
end

describe CoordAndTarget do
  it "compares the coordinate only" do
    CoordAndTarget.new(1, 2, 5).should eq CoordAndTarget.new(1, 2, 9)
    CoordAndTarget.new(1, 2).target.should eq ColumnCount.new(-1)
  end
end
