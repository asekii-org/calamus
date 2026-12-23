require "../spec_helper"

describe LineCount do
  it "does arithmetic with counts and integers" do
    (LineCount.new(3) + 2).should eq LineCount.new(5)
    (LineCount.new(3) - LineCount.new(5)).should eq LineCount.new(-2)
    (LineCount.new(7) // 2).should eq LineCount.new(3)
    (LineCount.new(-7) // 2).should eq LineCount.new(-4)
    LineCount.new(-7).tdiv(2).should eq LineCount.new(-3)
    (LineCount.new(7) % 3).should eq LineCount.new(1)
    (-LineCount.new(4)).should eq LineCount.new(-4)
    LineCount.new(-4).abs.should eq LineCount.new(4)
  end

  it "compares with counts and integers" do
    (LineCount.new(2) < LineCount.new(3)).should be_true
    (LineCount.new(2) < 3).should be_true
    (LineCount.new(2) == 2).should be_true
    LineCount.new(5).clamp(0, 3).should eq LineCount.new(3)
    LineCount.new(5).min(LineCount.new(2)).should eq LineCount.new(2)
  end

  it "has predicates and steps" do
    LineCount.zero.zero?.should be_true
    LineCount.new(1).positive?.should be_true
    LineCount.new(-1).negative?.should be_true
    LineCount.new(1).succ.should eq LineCount.new(2)
    LineCount.new(1).pred.should eq LineCount.zero
    LineCount.new(LineCount.new(4)).should eq LineCount.new(4)
  end

  it "keeps count types apart" do
    ByteCount.new(3).should_not eq CharCount.new(3)
  end
end
