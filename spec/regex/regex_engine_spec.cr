require "../spec_helper"

# Kakoune's regex VM unit tests (src/regex_vm.cc).
private class TestVM
  getter program : RegexEngine::Program
  @vm : RegexEngine::VM(Utf8::SliceIterator)
  @subject = ""

  def initialize(source : String, mode : RegexEngine::Mode = RegexEngine::Mode::None)
    flags = mode.backward? ? RegexEngine::CompileFlags::Backward : RegexEngine::CompileFlags::None
    @program = RegexEngine.compile(source, flags)
    @vm = RegexEngine::VM(Utf8::SliceIterator).new(@program, mode)
  end

  def exec(subject : String, flags : RegexEngine::ExecFlags = RegexEngine::ExecFlags::None) : Bool
    @subject = subject
    first, last = Utf8.iterators(subject.to_slice)
    @vm.exec(first, last, first, last, flags)
  end

  # Runs on the bytes of *subject* before *stop*, with all of it as subject.
  def exec(subject : String, stop : Int32) : Bool
    @subject = subject
    first, last = Utf8.iterators(subject.to_slice)
    @vm.exec(first, Utf8::SliceIterator.new(subject.to_slice, stop), first, last)
  end

  # Returns the text of group *index*.
  def group(index : Int32) : String
    first = save(index * 2)
    @subject.byte_slice(first, save(index * 2 + 1) - first)
  end

  # Returns the subject from save slot *slot* on.
  def rest(slot : Int32) : String
    first = save(slot)
    @subject.byte_slice(first, @subject.bytesize - first)
  end

  private def save(slot : Int32) : Int32
    @vm.captures[slot].not_nil!.index
  end
end

private SEARCH          = RegexEngine::Mode::Search
private BACKWARD_SEARCH = RegexEngine::Mode[Backward, Search]

describe RegexEngine do
  it "matches repeated literals" do
    vm = TestVM.new(%q(a*b))
    vm.exec("b").should be_true
    vm.exec("ab").should be_true
    vm.exec("aaab").should be_true
    vm.exec("acb").should be_false
    vm.exec("abc").should be_false
    vm.exec("").should be_false
  end

  it "matches line anchors" do
    vm = TestVM.new(%q(^a.*b$))
    vm.exec("afoob").should be_true
    vm.exec("ab").should be_true
    vm.exec("bab").should be_false
    vm.exec("").should be_false
  end

  it "records the last iteration of a repeated group" do
    vm = TestVM.new(%q(^(foo|qux|baz)+(bar)?baz$))
    vm.exec("fooquxbarbaz").should be_true
    vm.group(1).should eq "qux"
    vm.exec("fooquxbarbaze").should be_false
    vm.exec("quxbar").should be_false
    vm.exec("blahblah").should be_false
    vm.exec("bazbaz").should be_true
    vm.exec("quxbaz").should be_true
  end

  it "matches word boundaries" do
    vm = TestVM.new(%q(.*\b(foo|bar)\b.*))
    vm.exec("qux foo baz").should be_true
    vm.group(1).should eq "foo"
    vm.exec("quxfoobaz").should be_false
    vm.exec("bar").should be_true
    vm.exec("foobar").should be_false
  end

  it "matches alternations" do
    vm = TestVM.new(%q((foo|bar)))
    vm.exec("foo").should be_true
    vm.exec("bar").should be_true
    vm.exec("foobar").should be_false
  end

  it "matches character classes" do
    vm = TestVM.new(%q([aA]))
    vm.exec("a").should be_true
    vm.exec("A").should be_true
  end

  it "matches bounded repeats" do
    vm = TestVM.new(%q(a{3,5}b))
    vm.exec("aab").should be_false
    vm.exec("aaab").should be_true
    vm.exec("aaaaaab").should be_false
    vm.exec("aaaaab").should be_true
  end

  it "matches exact repeats" do
    vm = TestVM.new(%q(a{3}b))
    vm.exec("aab").should be_false
    vm.exec("aaab").should be_true
    vm.exec("aaaab").should be_false
  end

  it "matches repeats without a maximum" do
    vm = TestVM.new(%q(a{3,}b))
    vm.exec("aab").should be_false
    vm.exec("aaab").should be_true
    vm.exec("aaaaab").should be_true
  end

  it "matches repeats without a minimum" do
    vm = TestVM.new(%q(a{,3}b))
    vm.exec("b").should be_true
    vm.exec("ab").should be_true
    vm.exec("aaab").should be_true
    vm.exec("aaaab").should be_false
  end

  it "searches for the leftmost greedy match" do
    vm = TestVM.new(%q(f.*a(.*o)), SEARCH)
    vm.exec("blahfoobarfoobaz").should be_true
    vm.group(0).should eq "foobarfoo"
    vm.group(1).should eq "rfoo"
    vm.exec("mais que fais la police").should be_true
    vm.group(0).should eq "fais la po"
    vm.group(1).should eq " po"
  end

  it "matches non-ASCII characters in classes" do
    vm = TestVM.new(%q([àb-dX-Z-]{3,5}))
    vm.exec("cà-Y").should be_true
    vm.exec("àeY").should be_false
    vm.exec("dcbàX").should be_true
    vm.exec("efg").should be_false
  end

  it "makes bounded repeats greedy" do
    vm = TestVM.new(%q((a{3,5})a+))
    vm.exec("aaaaaa").should be_true
    vm.group(1).should eq "aaaaa"
  end

  it "makes bounded repeats lazy" do
    vm = TestVM.new(%q((a{3,5}?)a+))
    vm.exec("aaaaaa").should be_true
    vm.group(1).should eq "aaa"
  end

  it "backtracks into a lazy repeat" do
    TestVM.new(%q((a{3,5}?)a)).exec("aaaa").should be_true
  end

  it "matches digit escapes" do
    vm = TestVM.new(%q(\d{3}))
    vm.exec("123").should be_true
    vm.exec("1x3").should be_false
  end

  it "matches escapes inside classes" do
    vm = TestVM.new(%q([-\d]+))
    vm.exec("123-456").should be_true
    vm.exec("123_456").should be_false
  end

  it "matches negated escapes inside classes" do
    vm = TestVM.new(%q([ \H]+))
    vm.exec("abc ").should be_true
    vm.exec("a \t").should be_false
  end

  it "matches quoted text up to \\E" do
    TestVM.new(%q(\Q{}[]*+?\Ea+)).exec("{}[]*+?aa").should be_true
  end

  it "matches quoted text up to the end" do
    vm = TestVM.new(%q(\Q...))
    vm.exec("...").should be_true
    vm.exec("bla").should be_false
  end

  it "resets the match start at \\K" do
    vm = TestVM.new(%q(foo\Kbar))
    vm.exec("foobar").should be_true
    vm.group(0).should eq "bar"
    vm.exec("bar").should be_false
  end

  it "prefers the first alternative" do
    vm = TestVM.new(%q(foobaz|foo|foobar), SEARCH)
    vm.exec("foobar").should be_true
    vm.group(0).should eq "foo"
  end

  it "makes repeats lazy" do
    vm = TestVM.new(%q((fo+?).*))
    vm.exec("foooo").should be_true
    vm.group(1).should eq "fo"
  end

  it "matches lookaheads" do
    vm = TestVM.new(%q((?=fo[\w]).), SEARCH)
    vm.exec("barfoo").should be_true
    vm.group(0).should eq "f"
  end

  it "matches a negative lookbehind at the start" do
    TestVM.new(%q((?<!f).)).exec("f").should be_true
  end

  it "matches negative lookaheads" do
    vm = TestVM.new(%q((?!f[oa]o)...))
    vm.exec("foo").should be_false
    vm.exec("qux").should be_true
  end

  it "matches lookbehinds" do
    vm = TestVM.new(%q(...(?<=f\w.)))
    vm.exec("foo").should be_true
    vm.exec("qux").should be_false
  end

  it "matches negative lookbehinds" do
    vm = TestVM.new(%q(...(?<!foo)))
    vm.exec("foo").should be_false
    vm.exec("qux").should be_true
  end

  it "turns case insensitivity on midway" do
    TestVM.new(%q(Foo(?i)f[oB]+)).exec("FooFOoBb").should be_true
  end

  it "ignores case in ranges" do
    TestVM.new(%q((?i)[a-z]+)).exec("ABC").should be_true
  end

  it "matches an escaped bracket in a negated class" do
    vm = TestVM.new(%q([^\]]+))
    vm.exec("a]c").should be_false
    vm.exec("abc").should be_true
  end

  it "matches an escaped newline in a negated class" do
    vm = TestVM.new(%q([^:\n]+))
    vm.exec("\nbc").should be_false
    vm.exec("abc").should be_true
  end

  it "matches repeated non-capturing groups" do
    vm = TestVM.new(%q((?:foo)+))
    vm.exec("foofoofoo").should be_true
    vm.exec("barbarbar").should be_false
  end

  it "searches past escaped backslashes" do
    TestVM.new(%q((?<!\\)(?:\\\\)*"), SEARCH).exec("foo\"").should be_true
  end

  it "finds the end of a line before its newline" do
    vm = TestVM.new(%q($), SEARCH)
    vm.exec("foo\n").should be_true
    vm.rest(0).should eq "\n"
  end

  it "searches backward" do
    vm = TestVM.new(%q(fo{1,}), BACKWARD_SEARCH)
    vm.exec("foo1fooo2").should be_true
    vm.rest(1).should eq "2"
  end

  it "searches backward with lookarounds" do
    vm = TestVM.new(%q((?<=f)oo(b[ae]r)?(?=baz)), BACKWARD_SEARCH)
    vm.exec("foobarbazfoobazfooberbaz").should be_true
    vm.group(0).should eq "oober"
    vm.group(1).should eq "ber"
  end

  it "searches backward with lookbehinds after the match" do
    vm = TestVM.new(%q((baz|boz|foo|qux)(?<!baz)(?<!o)), BACKWARD_SEARCH)
    vm.exec("quxbozfoobaz").should be_true
    vm.group(0).should eq "boz"
  end

  it "searches backward for the last match" do
    vm = TestVM.new(%q(foo), BACKWARD_SEARCH)
    vm.exec("foofoo").should be_true
    vm.rest(1).should eq ""
  end

  it "searches backward for the end of a line" do
    vm = TestVM.new(%q($), BACKWARD_SEARCH)
    vm.exec("foo\nbar\nbaz\nqux", RegexEngine::ExecFlags::NotEndOfLine).should be_true
    vm.rest(0).should eq "\nqux"
    vm.exec("foo\nbar\nbaz\nqux").should be_true
    vm.rest(0).should eq ""
  end

  it "searches backward for the start of a line" do
    vm = TestVM.new(%q(^), BACKWARD_SEARCH)
    vm.exec("foo", RegexEngine::ExecFlags::NotBeginOfLine).should be_false
    vm.exec("foo").should be_true
    vm.exec("foo\nbar").should be_true
    vm.rest(0).should eq "bar"
  end

  it "searches backward for the start of the subject" do
    vm = TestVM.new(%q(\A\w+), BACKWARD_SEARCH)
    vm.exec("foo\nbar\nbaz").should be_true
    vm.group(0).should eq "foo"
  end

  it "searches backward for the end of the subject" do
    vm = TestVM.new(%q(\b\w+\z), BACKWARD_SEARCH)
    vm.exec("foo\nbar\nbaz").should be_true
    vm.group(0).should eq "baz"
  end

  it "searches backward for the rightmost match" do
    vm = TestVM.new(%q(a[^\n]*\n|\n), BACKWARD_SEARCH)
    vm.exec("foo\nbar\nb").should be_true
    vm.group(0).should eq "ar\n"
  end

  it "does not loop on repeated empty groups" do
    TestVM.new(%q(()*)).exec(" ").should be_false
  end

  it "matches empty alternatives between boundaries" do
    vm = TestVM.new(%q(\b(?<!-)(a|b|)(?!-)\b), SEARCH)
    vm.exec("# foo bar").should be_true
    vm.rest(0).should start_with "#"
  end

  it "matches an empty lookahead" do
    TestVM.new(%q((?=))).exec("").should be_true
  end

  it "searches without case" do
    TestVM.new(%q((?i)FOO), SEARCH).exec("foo").should be_true
  end

  it "searches an optional character before a lookahead" do
    vm = TestVM.new(%q(.?(?=foo)), SEARCH)
    vm.exec("afoo").should be_true
    vm.rest(0).should start_with "a"
  end

  it "searches a lookahead without case" do
    vm = TestVM.new(%q((?i)(?=Foo)), SEARCH)
    vm.exec("fOO").should be_true
    vm.rest(0).should start_with "f"
  end

  it "matches non-newline escapes and dot-matches-newline switches" do
    vm = TestVM.new(%q(a(?<=\N)\N+(?=.\N)\s(?S)d.+(?!.)\s(?<!\N)g))
    vm.exec("abc\ndef\ng").should be_true
    vm.exec("abc\ndef g").should be_false
  end

  it "matches overlapping ranges" do
    TestVM.new(%q([d-ea-dcf-k]+)).exec("abcde").should be_true
  end

  it "ignores case in a class" do
    TestVM.new(%q((?i)[a-c]+)).exec("bCa").should be_true
  end

  it "matches ranges of control characters" do
    TestVM.new(%q([\t-\r]+)).exec("\t\n\v\f\r").should be_true
  end

  it "shares equal character classes" do
    vm = TestVM.new(%q([\t-\r]\h+[\t-\r]))
    vm.program.character_classes.size.should eq 1
    vm.exec("\n  \f").should be_true
  end

  it "matches negated hex ranges" do
    vm = TestVM.new(%q([^\x00-\x7F]+))
    vm.exec("ascii").should be_false
    vm.exec("←↑→↓").should be_true
    vm.exec("😄😊😉").should be_true
  end

  it "matches negated unicode ranges" do
    vm = TestVM.new(%q([^\u000000-\u00ffff]+))
    vm.exec("ascii").should be_false
    vm.exec("←↑→↓").should be_false
    vm.exec("😄😊😉").should be_true
  end

  it "searches a multibyte literal" do
    TestVM.new(%q(д), SEARCH).exec("д").should be_true
  end

  it "stops the search at the end of the range" do
    TestVM.new(%q(ab), SEARCH).exec("fa😄ab", 4).should be_false
  end

  it "matches character escapes" do
    TestVM.new(%q(\0\x0A\u00260e\u00260F)).exec("\0\n☎☏").should be_true
  end

  it "searches a long repeat" do
    TestVM.new(%q(.{40}), SEARCH).exec("x" * 41).should be_true
  end

  it "computes the forward start characters" do
    vm = TestVM.new(%q((.{3,4}|f)oo), SEARCH)
    desc = vm.program.forward_start_desc.should_not be_nil
    desc.offset.should eq 4
    256.times { |byte| desc.map[byte].should eq(byte == 'f'.ord || byte == 'o'.ord) }
    vm.exec("xxxoo").should be_true
    vm.exec("xfoo").should be_true
    vm.exec("😄xoo").should be_false
  end

  it "computes the backward start characters" do
    vm = TestVM.new(%q(oo(.{3,4}|f)), BACKWARD_SEARCH)
    desc = vm.program.backward_start_desc.should_not be_nil
    desc.offset.should eq 4
    256.times { |byte| desc.map[byte].should eq(byte == 'f'.ord || byte == 'o'.ord) }
    vm.exec("ooxxx").should be_true
    vm.exec("oofx").should be_true
    vm.exec("oox😄").should be_false
  end

  it "records named groups" do
    vm = TestVM.new(%q((?<year>\d+)-(?<month>\d+)-(?<day>\d+)))
    vm.exec("2019-01-03").should be_true
    vm.group(1).should eq "2019"
    vm.group(2).should eq "01"
    vm.group(3).should eq "03"
    vm.program.named_captures.should eq [
      RegexEngine::NamedCapture.new("year", 1),
      RegexEngine::NamedCapture.new("month", 2),
      RegexEngine::NamedCapture.new("day", 3),
    ]
  end

  it "rejects quantifiers in lookarounds" do
    expect_raises(PatternError, "regex parse error: Quantifiers cannot be used in lookarounds at '(?=a*)<<<HERE>>>'") do
      TestVM.new(%q((?=a*)))
    end
  end

  it "rejects groups in lookarounds" do
    expect_raises(PatternError, "regex parse error: Lookaround can only contain literals, any chars or character classes at '(?=(a))<<<HERE>>>'") do
      TestVM.new(%q((?=(a))))
    end
  end

  it "rejects alternations in lookarounds" do
    expect_raises(PatternError, "regex parse error: Alternations cannot be used in lookarounds at '(?=a|<<<HERE>>>b)'") do
      TestVM.new(%q((?=a|b)))
    end
  end
end
