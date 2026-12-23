require "../spec_helper"

describe Registers do
  describe ".kind" do
    it "classifies names as Kakoune" do
      Registers.kind('a').should eq Registers::Kind::Static
      Registers.kind('A').should eq Registers::Kind::Static
      Registers.kind('"').should eq Registers::Kind::Static
      Registers.kind('/').should eq Registers::Kind::History
      Registers.kind('\\').should eq Registers::Kind::History
      Registers.kind('_').should eq Registers::Kind::Null
      Registers.kind('%').should eq Registers::Kind::Dynamic
      Registers.kind('3').should eq Registers::Kind::Dynamic
      Registers.kind('!').should be_nil
    end
  end

  describe ".resolve" do
    it "accepts single characters and long names" do
      Registers.resolve("a").should eq 'a'
      Registers.resolve("B").should eq 'b'
      Registers.resolve("slash").should eq '/'
      Registers.resolve("dquote").should eq '"'
    end

    it "raises for unknown names" do
      expect_raises(RegisterError, "no such register: 'nope'") { Registers.resolve("nope") }
      expect_raises(RegisterError) { Registers.resolve("!") }
    end
  end

  it "reads an empty register as one empty string" do
    Registers.new['a'].to_a.should eq [""]
  end

  it "stores the last list in a static register" do
    registers = Registers.new
    registers['a'] = ["x", "y"]
    registers['a'] = ["z"]
    registers['A'].to_a.should eq ["z"]
  end

  it "returns the main value or the last one" do
    registers = Registers.new
    registers['"'] = ["x", "y"]
    registers.main('"', 0).should eq "x"
    registers.main('"', 7).should eq "y"
  end

  it "keeps distinct history values newest first" do
    registers = Registers.new
    registers['/'] = ["a"]
    registers['/'] = ["b", "c"]
    registers['/'] = ["a"]
    registers['/'].to_a.should eq ["a", "b", "c"]
    registers.main('/', 2).should eq "a"
  end

  it "limits history registers" do
    registers = Registers.new
    (Registers::HISTORY_LIMIT + 5).times { |i| registers[':'] = [i.to_s] }
    registers[':'].size.should eq Registers::HISTORY_LIMIT
    registers[':'][0].should eq (Registers::HISTORY_LIMIT + 4).to_s
  end

  it "returns an empty main value for an empty history register" do
    Registers.new.main('|', 0).should eq ""
  end

  it "discards values set in the null register" do
    registers = Registers.new
    registers['_'] = ["x"]
    registers['_'].to_a.should eq [""]
    registers.main('_', 0).should eq ""
  end

  it "saves and restores" do
    registers = Registers.new
    registers['a'] = ["x"]
    saved = registers.save('a')
    registers['a'] = ["y"]
    registers.restore('a', saved)
    registers['a'].to_a.should eq ["x"]
  end

  it "restores history as given without empty values" do
    registers = Registers.new
    registers['/'] = ["a"]
    registers.restore('/', ["", "b", "c"])
    registers['/'].to_a.should eq ["b", "c"]
  end

  it "raises for dynamic and unknown registers" do
    registers = Registers.new
    expect_raises(RegisterError, "computed") { registers['.'] }
    expect_raises(RegisterError, "computed") { registers['0'] = ["x"] }
    expect_raises(RegisterError, "no such register") { registers['!'] }
  end
end
