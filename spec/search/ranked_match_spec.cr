require "../spec_helper"

private def preferred?(query : String, better : String, worse : String) : Bool
  RankedMatch.match(better, query).not_nil! < RankedMatch.match(worse, query).not_nil!
end

describe RankedMatch do
  describe ".match" do
    it "matches characters in order with smart case" do
      RankedMatch.match("countWordBoundaries", "cwb").should_not be_nil
      RankedMatch.match("countWordBoundaries", "cWB").should_not be_nil
      RankedMatch.match("countwordboundaries", "cWB").should be_nil
      RankedMatch.match("abc", "ca").should be_nil
    end

    it "rejects queries longer than the candidate" do
      RankedMatch.match("ab", "abc").should be_nil
    end

    it "matches every candidate with an empty query" do
      RankedMatch.match("anything", "").not_nil!.candidate.should eq "anything"
    end
  end

  it "ranks as Kakoune" do
    preferred?("so", "source", "source_data").should be_true
    preferred?("so", "source_data", "source").should be_false
    preferred?("so", "source", "source").should be_false
    preferred?("wo", "single/word", "multiw/ord").should be_true
    preferred?("foobar", "foo/bar/foobar", "foo/bar/baz").should be_true
    preferred?("db", "delete-buffer", "debug").should be_true
    preferred?("ct", "create_task", "constructor").should be_true
    preferred?("cla", "class", "class::attr").should be_true
    preferred?("meta", "meta/", "meta-a/").should be_true
    preferred?("find", "find(1p)", "findfs(8)").should be_true
    preferred?("fin", "find(1p)", "findfs(8)").should be_true
    preferred?("sys_find", "sys_find(1p)", "sys_findfs(8)").should be_true
    preferred?("", "init", "__init__").should be_true
    preferred?("ini", "init", "__init__").should be_true
    preferred?("", "a", "b").should be_true
    preferred?("expresins", "expresions", "expressionism's").should be_true
    preferred?("foo_b", "foo/bar/foo_bar.baz", "test/test_foo_bar.baz").should be_true
    preferred?("foo_b", "bar/bar_qux/foo_bar.baz", "foo/test_foo_bar.baz").should be_true
    preferred?("foo_bar", "bar/foo_bar.baz", "foo_bar/qux.baz").should be_true
    preferred?("fb", "foo_bar/", "foo.bar").should be_true
    preferred?("foo_bar", "test_foo_bar", "foo_test_bar").should be_true
    preferred?("rm.cc", "src/ranked_match.cc", "test/README.asciidoc").should be_true
    preferred?("luaremote", "src/script/LuaRemote.cpp", "tests/TestLuaRemote.cpp").should be_true
    preferred?("lang/haystack/needle.c", "git.evilcorp.com/language/haystack/aaa/needle.c", "git.evilcorp.com/aaa/ng/wrong-haystack/needle.cpp").should be_true
    preferred?("evilcorp-lint/bar.go", "scripts/evilcorp-lint/foo/bar.go", "src/evilcorp-client/foo/bar.go").should be_true
  end

  it "breaks ties by input sequence number" do
    a = RankedMatch.match("b", "").not_nil!
    b = RankedMatch.match("a", "").not_nil!
    a.input_sequence_number = 0
    b.input_sequence_number = 1
    (a < b).should be_true
  end

  it "sorts the best match first" do
    matches = ["source_data", "resource", "source"].compact_map { |word| RankedMatch.match(word, "so") }
    matches.sort.map(&.candidate).should eq ["source", "source_data", "resource"]
  end

  it "compares equal by candidate" do
    RankedMatch.match("abc", "a").should eq RankedMatch.match("abc", "b")
  end
end
