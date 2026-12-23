require "../spec_helper"

private def words(db : WordDB, query : String = "") : Array(String)
  db.find_matching(query).map(&.candidate).sort
end

describe WordDB do
  it "follows the buffer's edits as Kakoune" do
    buffer = Buffer.new(["tchou mutch\n", "tchou kanaky tchou\n", "\n", "tchaa tchaa\n", "allo\n"])
    db = WordDB.new(buffer)
    words(db).should eq ["allo", "kanaky", "mutch", "tchaa", "tchou"]
    db.occurrences("tchou").should eq 3
    db.occurrences("allo").should eq 1
    buffer.erase(Coord.new(1, 6)...Coord.new(4, 0))
    words(db).should eq ["allo", "mutch", "tchou"]
    buffer.insert(Coord.new(1, 0), "re")
    words(db).should eq ["allo", "mutch", "retchou", "tchou"]
  end

  it "filters by query" do
    db = WordDB.new(Buffer.new("tchou mutch allo\n"))
    words(db, "tc").should eq ["mutch", "tchou"]
    words(db, "TC").should be_empty
  end

  it "returns zero for absent words" do
    WordDB.new(Buffer.new("a\n")).occurrences("b").should eq 0
  end

  it "uses the extra word characters" do
    buffer = Buffer.new("foo-bar baz_qux\n")
    db = WordDB.new(buffer)
    words(db).should eq ["bar", "baz_qux", "foo"]
    db.extra_word_chars = ['-']
    words(db).should eq ["baz", "foo-bar", "qux"]
  end

  it "skips words longer than 100 bytes" do
    db = WordDB.new(Buffer.new("#{"a" * 101} b #{"c" * 100}\n"))
    words(db).should eq ["b", "c" * 100]
  end

  it "splits words at non-ASCII punctuation" do
    db = WordDB.new(Buffer.new("été—hiver\n"))
    words(db).should eq ["hiver", "été"]
  end
end
