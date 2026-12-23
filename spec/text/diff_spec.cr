require "../spec_helper"

private def apply(steps : Array(Diff::Step), a : Array, b : Array) : Array
  result = [] of typeof(a.first)
  i = j = 0
  steps.each do |step|
    case step.op
    in .keep?
      step.length.times do
        a[i].should eq b[j]
        result << a[i]
        i += 1
        j += 1
      end
    in .add?
      step.length.times do
        result << b[j]
        j += 1
      end
    in .remove?
      i += step.length
    end
  end
  i.should eq a.size
  j.should eq b.size
  result
end

private def lcs_length(a : Array, b : Array) : Int32
  table = Array.new(a.size + 1) { Array.new(b.size + 1, 0) }
  a.each_with_index do |x, i|
    b.each_with_index do |y, j|
      table[i + 1][j + 1] = x == y ? table[i][j] + 1 : Math.max(table[i][j + 1], table[i + 1][j])
    end
  end
  table[a.size][b.size]
end

describe Diff do
  it "diffs sequences" do
    Diff.compute("abc".chars, "abd".chars).should eq [
      Diff::Step.new(Diff::Op::Keep, 2),
      Diff::Step.new(Diff::Op::Remove, 1),
      Diff::Step.new(Diff::Op::Add, 1),
    ]
  end

  it "handles empty sides" do
    Diff.compute([] of Int32, [] of Int32).should be_empty
    Diff.compute([1, 2], [] of Int32).should eq [Diff::Step.new(Diff::Op::Remove, 2)]
    Diff.compute([] of Int32, [1, 2]).should eq [Diff::Step.new(Diff::Op::Add, 2)]
    Diff.compute([1, 2], [1, 2]).should eq [Diff::Step.new(Diff::Op::Keep, 2)]
  end

  it "finds minimal edit scripts" do
    random = Random.new(42)
    300.times do
      a = Array.new(random.rand(0..20)) { random.rand(0..3) }
      b = Array.new(random.rand(0..20)) { random.rand(0..3) }
      steps = Diff.compute(a, b)
      apply(steps, a, b).should eq b
      edits = steps.sum { |step| step.op.keep? ? 0 : step.length }
      edits.should eq a.size + b.size - 2 * lcs_length(a, b)
      steps.each_cons_pair { |x, y| x.op.should_not eq y.op }
    end
  end
end
