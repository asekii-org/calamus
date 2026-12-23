require "../spec_helper"

describe Pattern do
  describe ".new" do
    it "keeps the source" do
      Pattern.new(%q(\w+)).source.should eq %q(\w+)
    end

    it "raises on an invalid source" do
      expect_raises(PatternError, "regex parse error: ") { Pattern.new("a(b") }
    end

    it "raises on an unknown escape in a class" do
      expect_raises(PatternError, "unknown character class escape") { Pattern.new(%q([\y])) }
    end

    it "raises on a stray closing parenthesis" do
      expect_raises(PatternError, "unexpected ')'") { Pattern.new("a)") }
    end
  end

  describe "#group_count" do
    it "counts the groups" do
      Pattern.new("(a)(?:b)(?<c>c)").group_count.should eq 2
    end

    it "still counts the groups without groups" do
      Pattern.new("(a)(b)", groups: false).group_count.should eq 2
    end
  end

  describe "#group_index" do
    it "returns the index of a named group" do
      pattern = Pattern.new(%q((?<key>\w+)=(?<value>\w+)))
      pattern.group_index("key").should eq 1
      pattern.group_index("value").should eq 2
      pattern.group_index("other").should be_nil
    end
  end

  describe "#full_match?" do
    it "matches all of the string" do
      pattern = Pattern.new(%q(a+b))
      pattern.full_match?("aab").should be_true
      pattern.full_match?("aabc").should be_false
      pattern.full_match?("xaab").should be_false
    end
  end

  describe "#full_match" do
    it "returns the groups" do
      match = Pattern.new(%q((\d+)-(\d+))).full_match("12-345").should_not be_nil
      match.to_a.should eq ["12-345", "12", "345"]
    end

    it "returns nil when part of the string does not match" do
      Pattern.new(%q(\d+)).full_match("12a").should be_nil
    end

    it "records only the whole match without groups" do
      match = Pattern.new(%q((\d+)-(\d+)), groups: false).full_match("12-345").should_not be_nil
      match.to_a.should eq ["12-345", nil, nil]
    end
  end

  describe "#matches?" do
    it "searches the string" do
      pattern = Pattern.new("b+")
      pattern.matches?("abba").should be_true
      pattern.matches?("aaaa").should be_false
    end

    it "searches after the byte offset" do
      pattern = Pattern.new("a")
      pattern.matches?("ab", 1).should be_false
      pattern.matches?("ba", 1).should be_true
    end

    it "searches before the byte offset backward" do
      pattern = Pattern.new("a")
      pattern.matches?("ab", 1, backward: true).should be_true
      pattern.matches?("ba", 1, backward: true).should be_false
    end

    it "sees all of the string for anchors and lookarounds" do
      Pattern.new("^b").matches?("ab", 1).should be_false
      Pattern.new(%q(\bb)).matches?("ab", 1).should be_false
      Pattern.new("(?<=a)b").matches?("ab", 1).should be_true
    end

    it "raises when the byte offset is outside the string" do
      expect_raises(IndexError, "byte offset 3 is outside the string") { Pattern.new("a").matches?("ab", 3) }
      expect_raises(IndexError, "byte offset -1 is outside the string") { Pattern.new("a").matches?("ab", -1) }
    end

    it "raises when the byte offset is inside a character" do
      expect_raises(IndexError, "byte offset 1 is inside a character") { Pattern.new("a").matches?("éa", 1) }
    end
  end

  describe "#match" do
    it "returns the leftmost match" do
      match = Pattern.new(%q(\d+)).match("ab 12 345").should_not be_nil
      match.to_s.should eq "12"
      match.byte_begin.should eq 3
      match.byte_end.should eq 5
    end

    it "returns the first match after the byte offset" do
      match = Pattern.new(%q(\d+)).match("12 345", 2).should_not be_nil
      match[0].should eq "345"
      match.byte_begin.should eq 3
    end

    it "returns the last match backward" do
      match = Pattern.new(%q(\d+)).match("12 345 6", backward: true).should_not be_nil
      match[0].should eq "6"
    end

    it "returns the last match before the byte offset backward" do
      match = Pattern.new(%q(\d+)).match("12 345 6", 6, backward: true).should_not be_nil
      match[0].should eq "345"
    end

    it "counts byte offsets in bytes" do
      match = Pattern.new("b").match("éb").should_not be_nil
      match.byte_begin.should eq 2
    end

    it "returns nil without a match" do
      Pattern.new("x").match("abc").should be_nil
    end
  end

  describe "#each_match" do
    it "yields each match from the start" do
      matches = [] of String
      Pattern.new(%q(\w+)).each_match("foo bar baz") { |match| matches << match[0] }
      matches.should eq ["foo", "bar", "baz"]
    end

    it "yields each match from the end backward" do
      matches = [] of String
      Pattern.new(%q(\w+)).each_match("foo bar baz", backward: true) { |match| matches << match[0] }
      matches.should eq ["baz", "bar", "foo"]
    end

    it "yields empty matches once per position" do
      matches = [] of String
      Pattern.new("a*").each_match("baab") { |match| matches << match[0] }
      matches.should eq ["", "aa", "", ""]
    end
  end

  describe "#==" do
    it "compares sources and options" do
      Pattern.new("a+").should eq Pattern.new("a+")
      Pattern.new("a+").should_not eq Pattern.new("a*")
      Pattern.new("a+").should_not eq Pattern.new("a+", groups: false)
      Pattern.new("a+").hash.should eq Pattern.new("a+").hash
    end
  end

  describe "#to_s" do
    it "returns the source" do
      Pattern.new("a+").to_s.should eq "a+"
    end
  end

  describe "#inspect" do
    it "shows the source" do
      Pattern.new("a+").inspect.should eq %q(Pattern("a+"))
    end
  end
end

describe PatternMatch do
  pattern = Pattern.new(%q((?<key>\w+)=(?<value>\d+)?))

  it "returns the pattern and the string" do
    match = pattern.match("width=80").should_not be_nil
    match.pattern.should be pattern
    match.string.should eq "width=80"
  end

  it "counts the groups and the whole match" do
    pattern.match("width=80").should_not(be_nil).size.should eq 3
  end

  it "returns groups by index and by name" do
    match = pattern.match("width=80").should_not be_nil
    match[0].should eq "width=80"
    match[1].should eq "width"
    match["value"].should eq "80"
    match[2]?.should eq "80"
    match["key"]?.should eq "width"
  end

  it "returns the byte offsets of a group" do
    match = pattern.match("x width=80").should_not be_nil
    match.byte_begin(1).should eq 2
    match.byte_end(1).should eq 7
    match.byte_begin(2).should eq 8
    match.byte_end(2).should eq 10
  end

  it "returns nil for groups that did not take part or do not exist" do
    match = pattern.match("width=").should_not be_nil
    match[2]?.should be_nil
    match["value"]?.should be_nil
    match[3]?.should be_nil
    match["other"]?.should be_nil
    match.to_a.should eq ["width=", "width", nil]
  end

  it "raises for groups that did not take part" do
    match = pattern.match("width=").should_not be_nil
    expect_raises(IndexError, "capture group 2 was not matched") { match[2] }
    expect_raises(IndexError, "capture group 'value' was not matched") { match["value"] }
    expect_raises(IndexError, "capture group 2 was not matched") { match.byte_begin(2) }
  end

  it "raises for groups that do not exist" do
    match = pattern.match("width=80").should_not be_nil
    expect_raises(IndexError, "capture group 3 does not exist") { match[3] }
    expect_raises(KeyError, "capture group 'other' does not exist") { match["other"] }
  end

  it "shows the whole match" do
    match = pattern.match("x width=").should_not be_nil
    match.to_s.should eq "width="
    match.inspect.should eq %q(PatternMatch("width=" "width" nil))
  end
end
