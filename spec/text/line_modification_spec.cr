require "../spec_helper"

private def modification(old_line, new_line, removed, added) : LineModification
  LineModification.new(old_line, new_line, removed, added)
end

private def line_ranges(*ranges : Range(Int32, Int32)) : Array(Range(LineCount, LineCount))
  ranges.map { |range| LineCount.new(range.begin)...LineCount.new(range.end) }.to_a
end

private def added_ranges(set : LineRangeSet, range : Range) : Array(Range(LineCount, LineCount))
  added = [] of Range(LineCount, LineCount)
  set.add_range(range) { |part| added << part }
  added
end

# Applies the changes since *timestamp* to *old_lines* line by line and checks
# that the result matches the buffer, which proves the modifications are
# complete and correctly positioned.
private def apply_modifications(old_lines : Array(String), buffer : Buffer, modifications : Array(LineModification)) : Array(String)
  result = old_lines.dup
  modifications.reverse_each do |m|
    replacement = Array.new(m.num_added.to_i) { |i| buffer[m.new_line + i] }
    result[m.old_line.to_i, m.num_removed.to_i] = replacement
  end
  result
end

describe LineModification do
  it "reports how far following lines moved" do
    modification(3, 5, 2, 4).diff.should eq LineCount.new(4)
  end

  describe "Buffer#line_modifications" do
    # Ported from Kakoune's test_line_modifications.
    it "reports an erased line" do
      buffer = Buffer.new(["line 1\n", "line 2\n"])
      stamp = buffer.timestamp
      buffer.erase(Coord.new(1, 0)...Coord.new(2, 0))
      buffer.line_modifications(stamp).should eq [modification(1, 1, 1, 0)]
    end

    it "reports an appended line" do
      buffer = Buffer.new(["line 1\n", "line 2\n"])
      stamp = buffer.timestamp
      buffer.insert(Coord.new(2, 0), "line 3")
      buffer.line_modifications(stamp).should eq [modification(2, 2, 0, 1)]
    end

    it "merges an insertion and an erasure over the same lines" do
      buffer = Buffer.new(["line 1\n", "line 2\n", "line 3\n"])
      stamp = buffer.timestamp
      buffer.insert(Coord.new(1, 4), "hoho\nhehe")
      buffer.erase(Coord.new(0, 0)...Coord.new(1, 0))
      buffer.line_modifications(stamp).should eq [modification(0, 0, 2, 2)]
    end

    it "merges successive changes into one run" do
      buffer = Buffer.new(["line 1\n", "line 2\n", "line 3\n", "line 4\n"])
      stamp = buffer.timestamp
      buffer.erase(Coord.new(0, 0)...Coord.new(3, 0))
      buffer.insert(Coord.new(1, 0), "newline 1\nnewline 2\nnewline 3\n")
      buffer.erase(Coord.new(0, 0)...Coord.new(1, 0))
      buffer.line_modifications(stamp).should eq [modification(0, 0, 4, 3)]

      buffer.insert(Coord.new(3, 0), "newline 4\n")
      buffer.line_modifications(stamp).should eq [modification(0, 0, 4, 4)]
    end

    it "counts in-place edits of one line once" do
      buffer = Buffer.new(["line 1\n"])
      stamp = buffer.timestamp
      buffer.insert(Coord.new(0, 0), "n")
      buffer.insert(Coord.new(0, 1), "e")
      buffer.insert(Coord.new(0, 2), "w")
      buffer.line_modifications(stamp).should eq [modification(0, 0, 1, 1)]
    end

    it "is empty when nothing changed" do
      buffer = kakoune_buffer
      buffer.line_modifications(buffer.timestamp).should be_empty
    end

    it "keeps separate runs sorted and shifted" do
      buffer = Buffer.new(["a\n", "b\n", "c\n", "d\n", "e\n"])
      stamp = buffer.timestamp
      buffer.insert(Coord.new(3, 0), "x\ny\n")
      buffer.insert(Coord.new(0, 0), "z\n")
      buffer.line_modifications(stamp).should eq [modification(0, 0, 0, 1), modification(3, 4, 0, 2)]
    end

    it "describes random edits exactly" do
      random = Random.new(42)
      200.times do
        old_lines = Array.new(random.rand(1..8)) { |i| "line #{i}\n" }
        buffer = Buffer.new(old_lines.dup)
        stamp = buffer.timestamp
        random.rand(1..6).times do
          line = random.rand(buffer.line_count.to_i)
          from = Coord.new(line, random.rand(buffer.line_length(line).to_i))
          if random.next_bool
            text = random.next_bool ? "new\n" : "x"
            buffer.insert(from, text * random.rand(1..2))
          else
            to = buffer.advance(from, random.rand(0..12))
            buffer.erase(from...to)
          end
        end
        modifications = buffer.line_modifications(stamp)
        modifications.each_cons_pair { |a, b| a.new_line.should be < b.new_line }
        apply_modifications(old_lines, buffer, modifications).should eq lines_of(buffer)
      end
    end
  end
end

describe LineRangeSet do
  # Ported from Kakoune's test_line_range_set.
  it "adds and removes ranges" do
    set = LineRangeSet.new(Buffer.new("\n"))
    added_ranges(set, 0...5).should eq line_ranges(0...5)
    added_ranges(set, 10...15).should eq line_ranges(10...15)
    added_ranges(set, 5...10).should eq line_ranges(5...10)
    set.to_a.should eq line_ranges(0...15)
    added_ranges(set, 5...10).should be_empty
    set.remove_range(3...8)
    set.to_a.should eq line_ranges(0...3, 8...15)
  end

  it "yields only the gap when a range spans two ranges" do
    set = LineRangeSet.new(Buffer.new("\n"))
    set.add_range(0...7) { }
    set.add_range(9...15) { }
    added_ranges(set, 5...10).should eq line_ranges(7...9)
    set.to_a.should eq line_ranges(0...15)
  end

  it "merges with an overlapped range only" do
    set = LineRangeSet.new(Buffer.new("\n"))
    set.add_range(0...7) { }
    set.add_range(11...15) { }
    added_ranges(set, 5...10).should eq line_ranges(7...10)
    set.to_a.should eq line_ranges(0...10, 11...15)
    set.remove_range(8...13)
    set.to_a.should eq line_ranges(0...8, 13...15)
  end

  it "follows modifications that remove and add lines" do
    set = LineRangeSet.new(Buffer.new("\n"))
    set.add_range(0...5) { }
    set.add_range(10...15) { }
    set.update([modification(3, 3, 3, 1), modification(11, 9, 2, 4)])
    set.to_a.should eq line_ranges(0...3, 8...9, 13...15)
  end

  it "shrinks on removed lines" do
    set = LineRangeSet.new(Buffer.new("\n"))
    set.add_range(0...5) { }
    set.update([modification(2, 2, 2, 0)])
    set.to_a.should eq line_ranges(0...3)
  end

  it "splits on added lines" do
    set = LineRangeSet.new(Buffer.new("\n"))
    set.add_range(0...5) { }
    set.update([modification(2, 2, 0, 2)])
    set.to_a.should eq line_ranges(0...2, 4...7)
  end

  it "shifts ranges after a removal" do
    set = LineRangeSet.new(Buffer.new("\n"))
    [0...1, 5...10, 15...20, 25...30].each { |range| set.add_range(range) { } }
    set.update([modification(2, 2, 3, 0)])
    set.to_a.should eq line_ranges(0...1, 2...7, 12...17, 22...27)
  end

  it "accepts inclusive and line count ranges" do
    set = LineRangeSet.new(Buffer.new("\n"))
    set.add_range(LineCount.new(2)..LineCount.new(4)) { }
    set.to_a.should eq line_ranges(2...5)
    set.reset(0..0)
    set.to_a.should eq line_ranges(0...1)
  end

  it "ignores an empty modification list" do
    set = LineRangeSet.new(Buffer.new("\n"))
    set.add_range(1...3) { }
    set.update([] of LineModification)
    set.to_a.should eq line_ranges(1...3)
  end

  it "follows buffer edits" do
    buffer = Buffer.new(Array.new(10) { |i| "line #{i}\n" })
    set = LineRangeSet.new(buffer)
    set.add_range(0...10) { }
    buffer.insert(Coord.new(4, 0), "a\nb\n")
    buffer.erase(Coord.new(8, 0)...Coord.new(9, 0))
    set.to_a.should eq line_ranges(0...4, 6...11)
    set.update
    set.to_a.should eq line_ranges(0...4, 6...11)
    set.buffer.should be buffer
  end

  it "follows edits made between its own changes" do
    buffer = Buffer.new(Array.new(10) { |i| "line #{i}\n" })
    set = LineRangeSet.new(buffer)
    set.add_range(0...2) { }
    buffer.insert(Coord.new, "a\n")
    added_ranges(set, 0...4).should eq line_ranges(0...1, 3...4)
  end
end
