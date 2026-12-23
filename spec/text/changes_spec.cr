require "../spec_helper"

private def c(line, column) : Coord
  Coord.new(line, column)
end

# A value tracked through `Buffer#update_ranges` by its own coordinates.
private struct Mark
  getter first : Coord
  getter last : Coord
  getter name : String

  def initialize(@first, @last, @name)
  end

  def map_coords(& : Coord -> Coord) : Mark
    first = yield @first
    Mark.new(first, yield(@last), @name)
  end
end

# Returns sorted, disjoint, non-empty exclusive ranges in *buffer*.
private def random_ranges(buffer : Buffer, random : Random) : Array(Range(Coord, Coord))
  ranges = [] of Range(Coord, Coord)
  pos = Coord.new
  while ranges.size < 4
    pos = buffer.advance(pos, random.rand(1..6))
    break if buffer.end?(pos)
    to = buffer.advance(pos, random.rand(1..4))
    break if buffer.end?(to)
    ranges << (pos...to)
    pos = to
  end
  ranges
end

# Applies a random edit to *buffer* that stays out of *ranges* and keeps
# their text, or returns false when no gap is wide enough.
private def edit_outside(buffer : Buffer, ranges : Array(Range(Coord, Coord)), random : Random) : Bool
  gaps = [] of Range(Coord, Coord)
  previous = Coord.new
  ranges.each do |range|
    gaps << (previous...range.begin)
    previous = range.end
  end
  gaps << (previous...buffer.back_coord)
  gap = gaps.sample(random)
  return false if gap.begin > gap.end
  span = buffer.distance(gap.begin, gap.end).to_i
  if random.next_bool
    # An insertion at the end of a range would extend it.
    return false if span.zero?
    buffer.insert(buffer.advance(gap.begin, random.rand(1..span)), random.next_bool ? "new\nline" : "ab")
  else
    from = buffer.advance(gap.begin, random.rand(0..span))
    to = buffer.advance(from, random.rand(0..(span - buffer.distance(gap.begin, from).to_i)))
    buffer.erase(from...to)
  end
  true
end

describe "Buffer#update_ranges" do
  it "rejects unsorted ranges" do
    buffer = kakoune_buffer
    stamp = buffer.timestamp
    coords = [c(1, 0), c(0, 2)]
    buffer.insert(c(0, 0), "x")
    expect_raises(ArgumentError, "ranges must be sorted by position") do
      buffer.update_ranges(coords, stamp)
    end
  end

  it "moves coordinates after an insertion" do
    buffer = kakoune_buffer
    stamp = buffer.timestamp
    coords = [c(0, 2), c(1, 5), c(3, 1)]
    buffer.insert(c(1, 0), "tchou\nkanaky ")
    buffer.update_ranges(coords, stamp)
    coords.should eq [c(0, 2), c(2, 12), c(4, 1)]
  end

  it "moves coordinates inside erased text to its start" do
    buffer = kakoune_buffer
    stamp = buffer.timestamp
    coords = [c(1, 2), c(1, 10), c(2, 3)]
    buffer.erase(c(1, 5)...c(2, 1))
    buffer.update_ranges(coords, stamp)
    coords.should eq [c(1, 2), c(1, 5), c(1, 7)]
  end

  it "moves a coordinate at an insertion point after the inserted text" do
    buffer = kakoune_buffer
    stamp = buffer.timestamp
    coords = [c(0, 0), c(0, 4)]
    buffer.insert(c(0, 4), "XX")
    buffer.update_ranges(coords, stamp)
    coords.should eq [c(0, 0), c(0, 6)]
  end

  it "keeps exclusive and inclusive ranges" do
    buffer = kakoune_buffer
    stamp = buffer.timestamp
    ranges = [c(0, 0)...c(0, 4), c(1, 0)..c(1, 3)]
    buffer.insert(c(0, 0), "> ")
    buffer.update_ranges(ranges, stamp)
    ranges.should eq [c(0, 2)...c(0, 6), c(1, 0)..c(1, 3)]
    ranges[1].excludes_end?.should be_false
    buffer.string(ranges[0]).should eq "allo"
  end

  it "follows edits applied from the end of the buffer backward" do
    buffer = kakoune_buffer
    stamp = buffer.timestamp
    ranges = [c(0, 0)...c(0, 4), c(1, 0)...c(1, 4), c(3, 1)...c(3, 6)]
    buffer.insert(c(3, 0), "\n")
    buffer.insert(c(1, 8), " tu")
    buffer.erase(c(0, 4)...c(0, 6))
    buffer.update_ranges(ranges, stamp)
    ranges.map { |range| buffer.string(range) }.should eq ["allo", "mais", "youpi"]
  end

  it "updates values defining map_coords" do
    buffer = kakoune_buffer
    stamp = buffer.timestamp
    marks = [Mark.new(c(2, 1), c(2, 4), "hein")]
    buffer.insert(c(0, 0), "intro\n")
    buffer.update_ranges(marks, stamp)
    marks[0].first.should eq c(3, 1)
    marks[0].last.should eq c(3, 4)
    marks[0].name.should eq "hein"
  end

  it "follows a reload" do
    buffer = kakoune_buffer
    stamp = buffer.timestamp
    coords = [c(3, 1)]
    buffer.reload("allo ?\nnew\nmais que fais la police\n hein ?\n youpi\n")
    buffer.update_ranges(coords, stamp)
    coords.should eq [c(4, 1)]
  end

  it "does nothing when the buffer has not changed" do
    buffer = kakoune_buffer
    coords = [c(1, 1)]
    buffer.update_ranges(coords, buffer.timestamp)
    coords.should eq [c(1, 1)]
  end

  it "keeps the text of ranges that random edits avoid" do
    random = Random.new(7)
    300.times do
      buffer = Buffer.new(Array.new(random.rand(2..6)) { |i| "line number #{i}\n" })
      ranges = random_ranges(buffer, random)
      next if ranges.empty?
      texts = ranges.map { |range| buffer.string(range) }
      random.rand(1..5).times do
        step = buffer.timestamp
        break unless edit_outside(buffer, ranges, random)
        buffer.update_ranges(ranges, step)
      end
      ranges.map { |range| buffer.string(range) }.should eq texts
    end
  end

  it "keeps the text of ranges across batched random edits" do
    random = Random.new(11)
    300.times do
      buffer = Buffer.new(Array.new(random.rand(2..6)) { |i| "line number #{i}\n" })
      ranges = random_ranges(buffer, random)
      next if ranges.empty?
      texts = ranges.map { |range| buffer.string(range) }
      tracked = ranges.dup
      stamp = buffer.timestamp
      random.rand(1..5).times do
        step = buffer.timestamp
        break unless edit_outside(buffer, ranges, random)
        buffer.update_ranges(ranges, step)
      end
      buffer.update_ranges(tracked, stamp)
      tracked.should eq ranges
      tracked.map { |range| buffer.string(range) }.should eq texts
    end
  end
end

describe "Buffer#replace with many ranges" do
  it "replaces each range with its string" do
    buffer = kakoune_buffer
    ranges = [c(0, 0)...c(0, 4), c(1, 0)...c(1, 4), c(3, 1)...c(3, 6)]
    buffer.replace(ranges, ["hello", "but", "yay"])
    lines_of(buffer).should eq ["hello ?\n", "but que fais la police\n", " hein ?\n", " yay\n"]
    ranges.map { |range| buffer.string(range) }.should eq ["hello", "but", "yay"]
  end

  it "reuses the last string for the remaining ranges" do
    buffer = kakoune_buffer
    ranges = [c(0, 0)..c(0, 3), c(1, 0)..c(1, 3)]
    buffer.replace(ranges, ["X"])
    lines_of(buffer)[0, 2].should eq ["X ?\n", "X que fais la police\n"]
    ranges.should eq [c(0, 0)...c(0, 1), c(1, 0)...c(1, 1)]
  end

  it "erases every range when given no strings" do
    buffer = kakoune_buffer
    ranges = [c(0, 0)...c(0, 5), c(1, 0)...c(1, 5)]
    buffer.replace(ranges, [] of String)
    lines_of(buffer)[0, 2].should eq ["?\n", "que fais la police\n"]
    ranges.should eq [c(0, 0)...c(0, 0), c(1, 0)...c(1, 0)]
  end

  it "handles strings that add and remove lines" do
    buffer = kakoune_buffer
    ranges = [c(0, 0)...c(1, 0), c(2, 1)...c(2, 5)]
    buffer.replace(ranges, ["one\ntwo\n", "x\ny"])
    lines_of(buffer).should eq ["one\n", "two\n", "mais que fais la police\n", " x\n", "y ?\n", " youpi\n"]
    ranges.map { |range| buffer.string(range) }.should eq ["one\ntwo\n", "x\ny"]
  end

  it "records one undo step per commit" do
    buffer = kakoune_buffer
    buffer.replace([c(0, 0)...c(0, 4), c(1, 0)...c(1, 4)], ["a", "b"])
    buffer.commit_undo_group
    buffer.undo.should be_true
    lines_of(buffer).should eq KAKOUNE_LINES
  end
end

describe "Buffer#replace" do
  it "rejects overlapping ranges" do
    buffer = kakoune_buffer
    ranges = [c(0, 0)...c(0, 3), c(0, 2)...c(0, 4)]
    expect_raises(ArgumentError, "ranges must be sorted by position and must not overlap") do
      buffer.replace(ranges, ["a", "b"])
    end
    buffer.to_s.should eq KAKOUNE_LINES.join
  end
end
