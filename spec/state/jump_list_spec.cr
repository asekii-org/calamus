require "../spec_helper"

private def at(buffer : Buffer, line : Int) : SelectionList
  SelectionList.new(buffer, sel(line, 0))
end

private def line_of(list : SelectionList?) : Int32
  list.not_nil!.main.cursor.line.to_i
end

describe JumpList do
  it "starts empty" do
    jumps = JumpList.new
    jumps.jumps.size.should eq 0
    jumps.current_index.should eq 0
  end

  it "moves past each pushed position" do
    buffer = Buffer.new("1\n2\n3\n")
    jumps = JumpList.new
    jumps.push(at(buffer, 0))
    jumps.push(at(buffer, 1))
    jumps.current_index.should eq 2
  end

  it "drops equal positions when pushing" do
    buffer = Buffer.new("1\n2\n3\n")
    jumps = JumpList.new
    jumps.push(at(buffer, 0))
    jumps.push(at(buffer, 1))
    jumps.push(at(buffer, 0))
    jumps.jumps.map { |jump| line_of(jump) }.should eq [1, 0]
  end

  it "goes back after pushing the current position, then forward" do
    buffer = Buffer.new("1\n2\n3\n")
    jumps = JumpList.new
    jumps.push(at(buffer, 0))
    line_of(jumps.backward(at(buffer, 2))).should eq 0
    jumps.current_index.should eq 0
    jumps.jumps.size.should eq 2
    line_of(jumps.forward).should eq 2
    jumps.forward.should be_nil
  end

  it "does not push the current position when it is stored" do
    buffer = Buffer.new("1\n2\n3\n")
    jumps = JumpList.new
    jumps.push(at(buffer, 0))
    jumps.push(at(buffer, 1))
    jumps.backward(at(buffer, 2))
    line_of(jumps.backward(at(buffer, 1))).should eq 0
    jumps.jumps.size.should eq 3
  end

  it "returns nil when there is no previous position" do
    buffer = Buffer.new("1\n2\n")
    jumps = JumpList.new
    jumps.backward(at(buffer, 0)).should be_nil
    jumps.jumps.size.should eq 1
  end

  it "drops later positions when pushing after going back" do
    buffer = Buffer.new("1\n2\n3\n4\n")
    jumps = JumpList.new
    jumps.push(at(buffer, 0))
    jumps.push(at(buffer, 1))
    jumps.backward(at(buffer, 2), 2)
    jumps.push(at(buffer, 3))
    jumps.jumps.map { |jump| line_of(jump) }.should eq [0, 3]
  end

  it "pushes at a given index" do
    buffer = Buffer.new("1\n2\n3\n")
    jumps = JumpList.new
    jumps.push(at(buffer, 0))
    jumps.push(at(buffer, 1))
    jumps.push(at(buffer, 2), 0)
    jumps.jumps.map { |jump| line_of(jump) }.should eq [0, 2]
    expect_raises(IndexError) { jumps.push(at(buffer, 2), 5) }
  end

  it "follows the buffer's edits" do
    buffer = Buffer.new("1\n2\n")
    jumps = JumpList.new
    jumps.push(at(buffer, 1))
    buffer.insert(Coord.new(0, 0), "0\n")
    line_of(jumps.backward(at(buffer, 0))).should eq 2
  end

  it "returns copies" do
    buffer = Buffer.new("1\n2\n")
    jumps = JumpList.new
    jumps.push(at(buffer, 1))
    jump = jumps.backward(at(buffer, 0)).not_nil!
    jump.set([sel(0, 0)])
    line_of(jumps.jumps[0]).should eq 1
  end

  it "forgets a buffer" do
    a = Buffer.new("1\n2\n")
    b = Buffer.new("x\n")
    jumps = JumpList.new
    jumps.push(at(a, 0))
    jumps.push(at(b, 0))
    jumps.push(at(a, 1))
    jumps.forget(b)
    jumps.jumps.map(&.buffer.same?(a)).should eq [true, true]
    jumps.current_index.should eq 2
  end
end
