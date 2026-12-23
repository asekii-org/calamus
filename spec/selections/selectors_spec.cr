require "../spec_helper"

LOREM = <<-TEXT
  Lorem ipsum dolor sit amet, consectetur adipisicing elit, sed do eiusmod tempor
  incididunt ut labore et dolore magna aliqua.  Ut enim ad minim veniam, quis
  nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.
  Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore
  eu fugiat nulla pariatur.  Excepteur sint occaecat cupidatat non proident,
  sunt in culpa qui officia deserunt mollit anim id est laborum.

  TEXT

LOREM_LINE_1 = "Lorem ipsum dolor sit amet, consectetur adipisicing elit, sed do eiusmod tempor"

# Applies the block to each selection of the marked *text* and returns the
# selections' contents.
private def selected(text : String, mode : SelectMode = SelectMode::Replace, flip : Bool = false, & : Buffer, Selection -> Selection?) : Array(String)
  list = marked_list(text)
  list.map! { |sel| Selection.new(sel.cursor, sel.anchor) } if flip
  buffer = list.buffer
  list.reselect(mode) { |sel| yield buffer, sel }
  list.contents
end

private def whole_buffer(text : String) : SelectionList
  buffer = Buffer.new(text)
  SelectionList.new(buffer, Selection.new(Coord.new, buffer.back_coord))
end

private def nested_contents(list : SelectionList, selections : Array(Selection)) : Array(String)
  list.set(selections)
  list.contents
end

describe Selectors do
  describe ".to_next_word" do
    it "selects to the next word start" do
      selected("foo %(b)ar baz\n") { |b, s| Selectors.to_next_word(b, s) }.should eq ["bar "]
    end

    it "extends to the next word start" do
      selected("%(foo )bar baz\n", :extend) { |b, s| Selectors.to_next_word(b, s) }.should eq ["foo bar "]
    end

    it "selects to the next big word start" do
      selected("foo %(b)ar-baz qux\n") { |b, s| Selectors.to_next_word(b, s, word_type: :big_word) }.should eq ["bar-baz "]
    end

    it "extends to the next big word start" do
      selected("%(foo )bar-baz qux\n", :extend) { |b, s| Selectors.to_next_word(b, s, word_type: :big_word) }.should eq ["foo bar-baz "]
    end

    it "treats the extra word characters as word characters" do
      list = marked_list("a-word another'one\n")
      buffer = list.buffer
      extra = ['-', '\'']
      2.times { list.reselect { |s| Selectors.to_next_word(buffer, s, extra_word_chars: extra) } }
      list.contents.should eq ["another'one"]
    end

    it "steps over punctuation outside the ASCII range" do
      selected("“We ought to scrape this planet clean of every living thing on it,”\n") do |b, s|
        Selectors.to_next_word(b, s)
      end.should eq ["We "]
    end

    it "returns nil at the buffer's last character" do
      buffer = Buffer.new("a\n")
      Selectors.to_next_word(buffer, Selection.new(Coord.new(0, 1))).should be_nil
    end
  end

  describe ".to_next_word_end" do
    it "selects to the next word end" do
      selected("foo %(b)ar baz\n") { |b, s| Selectors.to_next_word_end(b, s) }.should eq ["bar"]
    end
  end

  describe ".to_previous_word" do
    it "selects to the previous word start" do
      selected("foo %(b)ar baz\n") { |b, s| Selectors.to_previous_word(b, s) }.should eq ["foo "]
    end

    it "selects to the previous big word start" do
      selected("foo %(b)ar baz\n") { |b, s| Selectors.to_previous_word(b, s, word_type: :big_word) }.should eq ["foo "]
    end

    it "extends to the previous word start" do
      selected("foo %(b)ar baz\n", :extend) { |b, s| Selectors.to_previous_word(b, s) }.should eq ["foo b"]
    end

    it "extends to the previous big word start" do
      selected("foo %(b)ar baz\n", :extend) { |b, s| Selectors.to_previous_word(b, s, word_type: :big_word) }.should eq ["foo b"]
    end

    it "treats underscores as punctuation without extra word characters" do
      selected("foo_%(b)ar\n") { |b, s| Selectors.to_previous_word(b, s, extra_word_chars: [] of Char) }.should eq ["_"]
    end

    it "returns nil at the buffer start" do
      buffer = Buffer.new("foo\n")
      Selectors.to_previous_word(buffer, Selection.new(Coord.new)).should be_nil
    end
  end

  describe ".to_char" do
    it "selects to the next occurrence" do
      selected("foo|%(bar)|baz\n") { |b, s| Selectors.to_char(b, s, '|') }.should eq ["r|"]
    end

    it "selects up to the next occurrence" do
      selected("foo|%(bar)|baz\n") { |b, s| Selectors.to_char(b, s, '|', inclusive: false) }.should eq ["r"]
    end

    it "selects to the previous occurrence" do
      selected("foo|%(bar)|baz\n") { |b, s| Selectors.to_char(b, s, '|', backward: true) }.should eq ["|bar"]
    end

    it "extends to the next occurrence" do
      selected("foo|%(bar)|baz\n", :extend) { |b, s| Selectors.to_char(b, s, '|') }.should eq ["bar|"]
    end

    it "extends to the previous occurrence" do
      selected("foo|%(bar)|baz\n", :extend) { |b, s| Selectors.to_char(b, s, '|', backward: true) }.should eq ["|b"]
    end

    it "selects to the countth occurrence" do
      selected("a,b,c,d\n") { |b, s| Selectors.to_char(b, s, ',', count: 2) }.should eq ["a,b,"]
    end

    it "returns nil without an occurrence" do
      buffer = Buffer.new("foo\n")
      Selectors.to_char(buffer, Selection.new(Coord.new), 'x').should be_nil
      Selectors.to_char(buffer, Selection.new(Coord.new(0, 2)), 'x', backward: true).should be_nil
    end
  end

  describe ".matching" do
    it "selects from the next bracket to its match" do
      selected("add(a, %(b)) {\n    return a and b\n}\n") { |b, s| Selectors.matching(b, s) }.should eq ["(a, b)"]
    end

    it "skips nested brackets" do
      selected("((a) b)\n") { |b, s| Selectors.matching(b, s) }.should eq ["((a) b)"]
    end

    it "searches backward" do
      selected("a (b) %(c)\n") { |b, s| Selectors.matching(b, s, backward: true) }.should eq ["(b)"]
    end

    it "returns nil without a bracket" do
      buffer = Buffer.new("abc\n")
      Selectors.matching(buffer, Selection.new(Coord.new)).should be_nil
    end

    it "rejects invalid pairs" do
      buffer = Buffer.new("abc\n")
      expect_raises(ArgumentError, "matching pairs must come in pairs") do
        Selectors.matching(buffer, Selection.new(Coord.new), pairs: {'(', ')', '['})
      end
      expect_raises(ArgumentError, "matching pairs can only be punctuation") do
        Selectors.matching(buffer, Selection.new(Coord.new), pairs: {'a', 'b'})
      end
    end
  end

  describe ".to_line_end" do
    it "moves to the line's last character" do
      selected("foo %(bar) baz\n") { |b, s| Selectors.to_line_end(b, s, collapse: true) }.should eq ["z"]
    end

    it "selects to the line's last character" do
      buffer = Buffer.new("foo bar\n")
      sel = Selectors.to_line_end(buffer, Selection.new(Coord.new(0, 4)))
      sel.anchor.should eq Coord.new(0, 4)
      sel.cursor.should eq Coord.new(0, 6)
      sel.cursor_and_target.target.should eq MAX_NON_EOL_COLUMN
    end

    it "stays on a line end" do
      selected("my line\n") { |b, s| Selectors.to_line_end(b, Selection.new(Coord.new(0, 7))) }.should eq ["\n"]
    end

    it "handles lines followed by empty lines" do
      text = "x" * 100 + "\n\n\n"
      selected(text) { |b, s| Selectors.to_line_end(b, s) }.should eq ["x" * 100]
    end
  end

  describe ".to_line_begin" do
    it "moves to the line start" do
      selected("foo %(bar) baz\n") { |b, s| Selectors.to_line_begin(b, s, collapse: true) }.should eq ["f"]
    end

    it "selects to the line start" do
      selected("foo %(bar) baz\n") { |b, s| Selectors.to_line_begin(b, s) }.should eq ["foo bar"]
    end
  end

  describe ".to_first_non_blank" do
    it "moves to the first non-blank character" do
      buffer = Buffer.new("   foo\n")
      Selectors.to_first_non_blank(buffer, Selection.new(Coord.new(0, 5))).should eq Selection.new(Coord.new(0, 3))
    end

    it "moves to the line end of a blank line" do
      buffer = Buffer.new("  \n")
      Selectors.to_first_non_blank(buffer, Selection.new(Coord.new)).should eq Selection.new(Coord.new(0, 2))
    end
  end

  describe ".whole_lines" do
    it "selects the line" do
      selected("foo\n") { |b, s| Selectors.whole_lines(b, s) }.should eq ["foo\n"]
    end

    it "extends to the lines touched" do
      selected("one %(line\ntwo lines\nthree) lines\n") { |b, s| Selectors.whole_lines(b, s) }.should eq ["one line\ntwo lines\nthree lines\n"]
    end

    it "keeps the direction" do
      buffer = Buffer.new("ab\ncd\n")
      sel = Selectors.whole_lines(buffer, sel(1, 1, 0, 1))
      sel.anchor.should eq Coord.new(1, 2)
      sel.cursor.should eq Coord.new(0, 0)
    end
  end

  describe ".trim_partial_lines" do
    it "keeps the whole lines" do
      selected("one %(line\ntwo lines\nthree) lines\n") { |b, s| Selectors.trim_partial_lines(b, s) }.should eq ["two lines\n"]
    end

    it "returns nil without a whole line" do
      buffer = Buffer.new("foo\n")
      Selectors.trim_partial_lines(buffer, sel(0, 1, 0, 2)).should be_nil
    end
  end

  describe ".word" do
    it "selects the word with its blanks" do
      selected("foo %(b)ar baz\n") { |b, s| Selectors.word(b, s) }.should eq ["bar "]
    end

    it "selects the inner word" do
      selected("foo %(b)ar baz\n") { |b, s| Selectors.word(b, s, inner: true) }.should eq ["bar"]
    end

    it "selects to the word end" do
      selected("foo %(b)ar baz\n") { |b, s| Selectors.word(b, s, side: :end) }.should eq ["bar "]
      selected("foo %(b)ar baz\n", :extend) { |b, s| Selectors.word(b, s, side: :end) }.should eq ["bar "]
    end

    it "selects to the word start" do
      selected("foo ba%(r) baz\n") { |b, s| Selectors.word(b, s, side: :begin) }.should eq ["bar"]
      selected("foo ba%(r) baz\n", :extend) { |b, s| Selectors.word(b, s, side: :begin) }.should eq ["bar"]
    end

    it "selects big words" do
      selected("foo %(b)ar-baz qux\n") { |b, s| Selectors.word(b, s, word_type: :big_word) }.should eq ["bar-baz "]
      selected("foo %(b)ar-baz qux\n") { |b, s| Selectors.word(b, s, inner: true, word_type: :big_word) }.should eq ["bar-baz"]
      selected("foo %(b)ar-baz qux\n") { |b, s| Selectors.word(b, s, side: :end, word_type: :big_word) }.should eq ["bar-baz "]
      selected("foo bar-ba%(z) qux\n") { |b, s| Selectors.word(b, s, side: :begin, word_type: :big_word) }.should eq ["bar-baz"]
    end

    it "returns nil off a word" do
      buffer = Buffer.new("foo bar\n")
      Selectors.word(buffer, Selection.new(Coord.new(0, 3))).should be_nil
    end
  end

  describe ".number" do
    it "selects the number" do
      selected("x %(1)23.45 y\n") { |b, s| Selectors.number(b, s) }.should eq ["123.45"]
    end

    it "stops at the decimal point when inner" do
      selected("x %(1)23.45 y\n") { |b, s| Selectors.number(b, s, inner: true) }.should eq ["123"]
    end

    it "includes the sign" do
      selected("x -%(1)2 y\n") { |b, s| Selectors.number(b, s) }.should eq ["-12"]
    end

    it "selects non-ASCII digits" do
      selected("x %(٣)٤ y\n") { |b, s| Selectors.number(b, s) }.should eq ["٣٤"]
    end

    it "returns nil off a number" do
      buffer = Buffer.new("x 1\n")
      Selectors.number(buffer, Selection.new(Coord.new)).should be_nil
    end
  end

  describe ".sentence" do
    it "ends at fullwidth sentence marks" do
      selected("%(一)二。三。\n") { |b, s| Selectors.sentence(b, s, inner: true) }.should eq ["一二。"]
    end

    it "selects the sentence with its blanks" do
      selected("%(Lorem ipsum)" + LOREM.lchop("Lorem ipsum")) { |b, s| Selectors.sentence(b, s) }
        .should eq [LOREM_LINE_1 + "\nincididunt ut labore et dolore magna aliqua.  "]
    end

    it "selects the inner sentence" do
      selected("%(Lorem ipsum)" + LOREM.lchop("Lorem ipsum")) { |b, s| Selectors.sentence(b, s, inner: true) }
        .should eq [LOREM_LINE_1 + "\nincididunt ut labore et dolore magna aliqua."]
    end

    it "selects to the sentence end" do
      selected(LOREM) { |b, s| Selectors.sentence(b, s, side: :end) }
        .should eq [LOREM_LINE_1 + "\nincididunt ut labore et dolore magna aliqua.  "]
      selected("%(Lorem ipsum)" + LOREM.lchop("Lorem ipsum"), :extend) { |b, s| Selectors.sentence(b, s, side: :end) }
        .should eq [LOREM_LINE_1 + "\nincididunt ut labore et dolore magna aliqua.  "]
    end

    it "selects to the sentence start" do
      text = LOREM.sub("et dolore magna aliqua.", "et %(dolore magna aliqua).")
      selected(text) { |b, s| Selectors.sentence(b, s, side: :begin) }
        .should eq [LOREM_LINE_1 + "\nincididunt ut labore et dolore magna aliqua"]
      selected(text, :extend) { |b, s| Selectors.sentence(b, s, side: :begin) }
        .should eq [LOREM_LINE_1 + "\nincididunt ut labore et d"]
    end

    it "selects count sentences to the end" do
      selected("%(a b) c. d e. f.\n", :extend) { |b, s| Selectors.sentence(b, s, side: :end, count: 2) }.should eq ["a b c. d e. "]
      selected("%(a b) c. d e. f g.\n", flip: true) { |b, s| Selectors.sentence(b, s, side: :end, count: 2) }.should eq ["a b c. d e. "]
      selected("a b.\n\nc d.\n") { |b, s| Selectors.sentence(b, s, side: :end, count: 9) }.should eq ["a b."]
    end

    it "selects count sentences to the start" do
      selected("a b. c d. e %(f)\n") { |b, s| Selectors.sentence(b, s, side: :begin, count: 2) }.should eq ["c d. e f"]
      selected("a b. c d. e %(f g)\n", :extend, flip: true) { |b, s| Selectors.sentence(b, s, side: :begin, count: 2) }.should eq ["c d. e f g"]
      selected("a b.\n\nc d. %(e) f.\n") { |b, s| Selectors.sentence(b, s, side: :begin, count: 9) }.should eq ["a b.\n\nc d."]
    end
  end

  describe ".paragraph" do
    text = "a\nb\n\n%(c)\nd\n\ne\nf\n"

    it "selects the paragraph with its empty lines" do
      selected(text) { |b, s| Selectors.paragraph(b, s) }.should eq ["c\nd\n\n"]
    end

    it "selects the inner paragraph" do
      selected(text) { |b, s| Selectors.paragraph(b, s, inner: true) }.should eq ["c\nd\n"]
    end

    it "selects to the paragraph start" do
      selected(text) { |b, s| Selectors.paragraph(b, s, side: :begin) }.should eq ["a\nb\n\n"]
      selected(text, :extend) { |b, s| Selectors.paragraph(b, s, side: :begin) }.should eq ["a\nb\n\nc"]
    end

    it "selects to the paragraph end" do
      selected(text) { |b, s| Selectors.paragraph(b, s, side: :end) }.should eq ["c\nd\n\n"]
      selected(text, :extend) { |b, s| Selectors.paragraph(b, s, side: :end) }.should eq ["c\nd\n\n"]
    end

    it "selects count paragraphs to the end" do
      selected("%(a)\nb\n\nc\nd\n\ne\n") { |b, s| Selectors.paragraph(b, s, side: :end, count: 2) }.should eq ["a\nb\n\nc\nd\n\n"]
      selected("%(a\nb)\n\nc\nd\n\ne\n", :extend) { |b, s| Selectors.paragraph(b, s, side: :end, count: 2) }.should eq ["a\nb\n\nc\nd\n\n"]
      selected("%(a)\nb\n\nc\n") { |b, s| Selectors.paragraph(b, s, side: :end, count: 9) }.should eq ["a\nb\n\nc\n"]
    end

    it "selects count paragraphs to the start" do
      selected("a\n\nb\nc\n\nd\n%(e)\nf\n") { |b, s| Selectors.paragraph(b, s, side: :begin, count: 2) }.should eq ["b\nc\n\nd\ne"]
      selected("a\n\nb\n\nc\n%(d\ne)\n", :extend, flip: true) { |b, s| Selectors.paragraph(b, s, side: :begin, count: 2) }.should eq ["b\n\nc\nd\ne"]
    end
  end

  describe ".whitespaces" do
    it "selects non-ASCII blanks" do
      selected("a%(\u3000)\u00A0 b\n") { |b, s| Selectors.whitespaces(b, s) }.should eq ["\u3000\u00A0 "]
    end

    it "selects the blanks and drops selections off them" do
      selected("wo%(r)d\nfoo %( ) bar\nbaz%( )qux\n") { |b, s| Selectors.whitespaces(b, s) }.should eq ["   ", " "]
    end

    it "includes line ends unless inner" do
      buffer = Buffer.new("a \n b\n")
      Selectors.whitespaces(buffer, Selection.new(Coord.new(0, 1))).should eq sel(0, 1, 1, 0)
      Selectors.whitespaces(buffer, Selection.new(Coord.new(0, 1)), inner: true).should eq sel(0, 1, 0, 1)
    end
  end

  describe ".indent" do
    text = "\n  foo(%(b)ar)\n\n"

    it "selects the indented block" do
      selected(text) { |b, s| Selectors.indent(b, s) }.should eq ["\n  foo(bar)\n\n"]
    end

    it "leaves out blank edge lines when inner" do
      selected(text) { |b, s| Selectors.indent(b, s, inner: true) }.should eq ["  foo(bar)\n"]
      selected("foo():\n    foo\n\n    bar\n") do |b, s|
        Selectors.indent(b, Selection.new(Coord.new(2, 0)), inner: true)
      end.should eq ["    foo\n\n    bar\n"]
    end

    it "selects to the block start" do
      selected(text) { |b, s| Selectors.indent(b, s, side: :begin) }.should eq ["\n  foo(b"]
      selected(text, :extend) { |b, s| Selectors.indent(b, s, side: :begin) }.should eq ["\n  foo(b"]
    end

    it "selects to the block end" do
      selected(text) { |b, s| Selectors.indent(b, s, side: :end) }.should eq ["bar)\n\n"]
      selected(text, :extend) { |b, s| Selectors.indent(b, s, side: :end) }.should eq ["bar)\n\n"]
    end

    it "expands tabs to the tabstop" do
      buffer = Buffer.new("        foo\n\tbar\n")
      Selectors.indent(buffer, Selection.new(Coord.new)).should eq sel(0, 0, 1, 4)
      Selectors.indent(buffer, Selection.new(Coord.new), tabstop: 4).should eq sel(0, 0, 0, 11)
    end
  end

  describe ".argument" do
    it "selects the argument with its delimiter" do
      selected("something(first, \"someth%(i)ng\", another);\n") { |b, s| Selectors.argument(b, s) }.should eq [" \"something\","]
    end

    it "extends to the argument start" do
      selected("something(first, \"someth%(i)ng\", another);\n", :extend) { |b, s| Selectors.argument(b, s, side: :begin) }.should eq [" \"somethi"]
    end

    it "selects the countth enclosing argument" do
      text = "somehing (with some parens, (and%( )some, blub and), other stuff)\n"
      selected(text) { |b, s| Selectors.argument(b, s, count: 2) }.should eq [" (and some, blub and),"]
      selected(text) { |b, s| Selectors.argument(b, s, inner: true, count: 2) }.should eq ["(and some, blub and)"]
    end

    it "selects the inner argument" do
      selected("somehing (with some parens, and%( )some, other stuff)\n") { |b, s| Selectors.argument(b, s, inner: true) }.should eq ["and some"]
    end

    it "selects to the argument end" do
      selected("somehing (with some parens, and%( )some, other stuff)\n") { |b, s| Selectors.argument(b, s, side: :end) }.should eq [" some,"]
      selected("something (with a paren, and %(some) stuff, and more)\n", :extend) { |b, s| Selectors.argument(b, s, side: :end) }.should eq ["some stuff,"]
    end

    it "selects to the argument start" do
      selected("something (with a p%(a)ren, and some stuff)\n") { |b, s| Selectors.argument(b, s, side: :begin) }.should eq ["with a pa"]
    end

    it "stays inside the buffer at its start" do
      selected(",a\n") { |b, s| Selectors.argument(b, s, inner: true) }.should eq [","]
    end
  end

  describe ".nested_words" do
    text = "foo bar-baz foo_bar\nfoo.bar bàz\n"

    it "selects the words with their blanks" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_words(list)).should eq ["foo ", "bar", "baz ", "foo_bar", "foo", "bar ", "bàz"]
    end

    it "selects the inner words" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_words(list, inner: true)).should eq ["foo", "bar", "baz", "foo_bar", "foo", "bar", "bàz"]
    end

    it "selects big words" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_words(list, word_type: :big_word)).should eq ["foo ", "bar-baz ", "foo_bar", "foo.bar ", "bàz"]
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_words(list, inner: true, word_type: :big_word)).should eq ["foo", "bar-baz", "foo_bar", "foo.bar", "bàz"]
    end

    it "raises without a word" do
      list = whole_buffer("  \n")
      expect_raises(NoSelectionsError, "nothing selected") { Selectors.nested_words(list) }
    end
  end

  describe ".nested_numbers" do
    text = "1 23 456- -789 . -. 1.23 -5.67 1. .89\n"

    it "selects the numbers" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_numbers(list)).should eq ["1", "23", "456", "-789", "1.23", "-5.67", "1.", ".89"]
    end

    it "splits numbers at decimal points when inner" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_numbers(list, inner: true)).should eq ["1", "23", "456", "-789", "1", "23", "-5", "67", "1", "89"]
    end
  end

  describe ".nested_sentences" do
    text = "foo bar baz; foo qux.\nfoo baz\nbar ? Qux !\n"

    it "selects the sentences with their spaces" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_sentences(list)).should eq ["foo bar baz; ", "foo qux.", "foo baz\nbar ? ", "Qux !"]
    end

    it "selects the inner sentences" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_sentences(list, inner: true)).should eq ["foo bar baz;", "foo qux.", "foo baz\nbar ?", "Qux !"]
    end

    it "stays inside a one-character selection" do
      buffer = Buffer.new("foo\n")
      list = SelectionList.new(buffer, Selection.new(Coord.new))
      nested_contents(list, Selectors.nested_sentences(list)).should eq ["f"]
    end
  end

  describe ".nested_paragraphs" do
    text = "foo bar baz\nfoo bar\n\nbaz qux foo\n\n\nfoo\n"

    it "selects the paragraphs with their empty lines" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_paragraphs(list)).should eq ["foo bar baz\nfoo bar\n\n", "baz qux foo\n\n\n", "foo\n"]
    end

    it "selects the inner paragraphs" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_paragraphs(list, inner: true)).should eq ["foo bar baz\nfoo bar\n", "baz qux foo\n", "foo\n"]
    end

    it "stops at the selection end" do
      list = whole_buffer("a\n\n\n")
      nested_contents(list, Selectors.nested_paragraphs(list, inner: true)).should eq ["a\n"]
    end
  end

  describe ".nested_whitespaces" do
    text = "foo bar  baz\nqux\n"

    it "selects the blanks and line ends" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_whitespaces(list)).should eq [" ", "  ", "\n", "\n"]
    end

    it "selects the inner blanks" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_whitespaces(list, inner: true)).should eq [" ", "  "]
    end
  end

  describe ".nested_indents" do
    text = "def a\n  x\n\n  y\nend\n\ndef b\n  z\nend\n"

    it "selects each block with the blank lines after it" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_indents(list)).should eq ["def a\n  x\n\n  y\n", "end\n\n", "def b\n  z\n", "end\n"]
    end

    it "leaves out trailing blank lines when inner" do
      list = whole_buffer(text)
      nested_contents(list, Selectors.nested_indents(list, inner: true)).should eq ["def a\n  x\n\n  y\n", "end\n", "def b\n  z\n", "end\n"]
    end

    it "keeps to the lines of the selections" do
      list = SelectionList.new(Buffer.new(text), sel(1, 1, 3, 0))
      nested_contents(list, Selectors.nested_indents(list)).should eq ["  x\n\n", "  y\n"]
    end

    it "counts tabs up to the tabstop" do
      list = whole_buffer("    x\n\ty\n")
      nested_contents(list, Selectors.nested_indents(list)).should eq ["    x\n\ty\n"]
      nested_contents(list, Selectors.nested_indents(list, tabstop: 4)).should eq ["    x\n", "\ty\n"]
    end

    it "raises when only blank lines are selected" do
      list = whole_buffer("\n  \n")
      expect_raises(NoSelectionsError, "nothing selected") { Selectors.nested_indents(list) }
    end
  end

  describe ".nested_arguments" do
    text = "foo(), bar(baz(), qux(foo{})), 10, {}\n"

    it "selects the arguments with their delimiters" do
      list = marked_list(text)
      list.reselect { |s| Selectors.to_line_end(list.buffer, s) }
      nested_contents(list, Selectors.nested_arguments(list)).should eq ["foo(),", " bar(baz(), qux(foo{})),", " 10,", " {}"]
    end

    it "selects the inner arguments" do
      list = marked_list(text)
      list.reselect { |s| Selectors.to_line_end(list.buffer, s) }
      nested_contents(list, Selectors.nested_arguments(list, inner: true)).should eq ["foo()", "bar(baz(), qux(foo{}))", "10", "{}"]
    end
  end
end

describe SelectionList do
  describe "#reselect" do
    merges = [
      {sel(0, 1, 0, 2), sel(0, 3, 0, 4), sel(0, 1, 0, 4)},
      {sel(0, 1, 0, 2), sel(0, 1, 0, 2), sel(0, 1, 0, 2)},
      {sel(0, 1, 0, 2), sel(0, 0, 0, 0), sel(0, 1, 0, 0)},
      {sel(0, 1, 0, 2), sel(0, 0, 0, 3), sel(0, 0, 0, 3)},
      {sel(0, 1, 0, 3), sel(0, 4, 0, 2), sel(0, 1, 0, 2)},
      {sel(0, 1, 0, 2), sel(0, 1, 0, 1), sel(0, 1, 0, 1)},
    ]
    merges.each do |(start, result, expected)|
      it "extends #{start} with #{result} to #{expected}" do
        list = SelectionList.new(Buffer.new("abcdef\n"), start)
        list.reselect(:extend) { result }
        list.main.should eq expected
      end
    end

    it "adds the main selection's result as the new main" do
      list = SelectionList.new(Buffer.new("foo bar baz\n"), Selection.new(Coord.new))
      list.reselect(:append) { sel(0, 8, 0, 10) }
      list.contents.should eq ["f", "baz"]
      list.main_index.should eq 1
      list.reselect(:append) { nil }
      list.size.should eq 2
    end

    it "drops selections without a result and keeps the main one" do
      buffer = Buffer.new("abcdef\n")
      list = SelectionList.new(buffer, [sel(0, 0), sel(0, 2), sel(0, 4)])
      list.reselect { |s| s.cursor.column.zero? ? nil : s }
      list.to_a.should eq [sel(0, 2), sel(0, 4)]
      list.main_index.should eq 1
    end

    it "makes the previous selection main when the main one is dropped" do
      buffer = Buffer.new("abcdef\n")
      list = SelectionList.new(buffer, [sel(0, 0), sel(0, 2), sel(0, 4)])
      list.reselect { |s| s.cursor.column == 4 ? nil : s }
      list.main.should eq sel(0, 2)
    end

    it "raises when every selection is dropped" do
      list = SelectionList.new(Buffer.new("abc\n"), Selection.new(Coord.new))
      expect_raises(NoSelectionsError) { list.reselect { nil } }
      list.size.should eq 1
    end

    it "rejects results outside the buffer" do
      list = SelectionList.new(Buffer.new("abc\n"), Selection.new(Coord.new))
      expect_raises(ArgumentError) { list.reselect { sel(5, 0) } }
      list.main.should eq sel(0, 0)
    end

    it "merges overlapping results" do
      list = SelectionList.new(Buffer.new("foo bar\n"), [sel(0, 0), sel(0, 1)])
      list.reselect { |s| Selectors.word(list.buffer, s) }
      list.contents.should eq ["foo "]
    end
  end
end
