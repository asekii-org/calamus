require "../spec_helper"

private def iterators(text : String)
  Utf8.iterators(text.to_slice)
end

describe Utf8 do
  it "reads codepoints of every length" do
    it, end_it = iterators("aé中😀")
    ["a", "é", "中", "😀"].each do |expected|
      cp, it = Utf8.read(it, end_it)
      cp.should eq expected[0]
    end
    it.should eq end_it
  end

  it "reads stray bytes as negative codepoints" do
    it, end_it = iterators("\x80a")
    cp, it = Utf8.read(it, end_it)
    cp.ord.should eq -128
    Utf8.codepoint(it, end_it).should eq 'a'
  end

  it "sizes codepoints" do
    Utf8.codepoint_size('a').should eq 1
    Utf8.codepoint_size('é').should eq 2
    Utf8.codepoint_size('中').should eq 3
    Utf8.codepoint_size('😀').should eq 4
    Utf8.codepoint_size(0xE4_u8).should eq 3
  end

  it "steps between characters" do
    it, end_it = iterators("é中")
    begin_it = it
    it = Utf8.next(it, end_it)
    it.index.should eq 2
    it = Utf8.next(it, end_it)
    it.should eq end_it
    Utf8.previous(it, begin_it).index.should eq 2
    Utf8.character_start(end_it - 1, begin_it).index.should eq 2
  end

  it "advances by characters" do
    it, end_it = iterators("a中b")
    Utf8.advance(it, end_it, CharCount.new(2)).index.should eq 4
    Utf8.advance(end_it, it, CharCount.new(-2)).index.should eq 1
  end

  it "measures distances" do
    it, end_it = iterators("a中b")
    Utf8.distance(it, end_it).should eq CharCount.new(3)
  end

  it "reads the previous codepoint" do
    it, end_it = iterators("a中")
    Utf8.prev_codepoint(end_it, it).should eq '中'
    Utf8.prev_codepoint(it, it).should be_nil
  end
end

describe Calamus::Unicode do
  it "classifies characters" do
    Calamus::Unicode.word?('a').should be_true
    Calamus::Unicode.word?('_').should be_true
    Calamus::Unicode.word?('é').should be_true
    Calamus::Unicode.word?('-').should be_false
    Calamus::Unicode.word?('-', ['-']).should be_true
    Calamus::Unicode.word?('-', WordType::BigWord).should be_true
    Calamus::Unicode.blank?(' ').should be_true
    Calamus::Unicode.horizontal_blank?('\n').should be_false
    Calamus::Unicode.categorize('\n').should eq CharCategory::EndOfLine
    Calamus::Unicode.categorize(' ').should eq CharCategory::Blank
    Calamus::Unicode.categorize('x').should eq CharCategory::Word
    Calamus::Unicode.categorize('+').should eq CharCategory::Punctuation
  end

  it "splits grapheme clusters" do
    clusters = [] of {Int32, Int32, Int32}
    Calamus::Unicode.each_cluster("a中e\u0301👍🏽\t\xFF".to_slice) { |o, s, w| clusters << {o, s, w} }
    clusters.should eq [{0, 1, 1}, {1, 3, 2}, {4, 3, 1}, {7, 8, 2}, {15, 1, 1}, {16, 1, 1}]
    Calamus::Unicode.cluster_at("x👍🏽".to_slice, 3).should eq({1, 9})
  end

  it "changes case" do
    Calamus::Unicode.to_lower('A').should eq 'a'
    Calamus::Unicode.to_upper('é').should eq 'É'
    Calamus::Unicode.lower?('a').should be_true
    Calamus::Unicode.upper?('a').should be_false
  end
end
