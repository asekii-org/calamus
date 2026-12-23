require "../spec_helper"

private BRACKET_TEXT = "{foo [bar { baz[] }]}"

# Selects the object around each selection of *list* and returns the
# selections' contents.
private def surrounded(list : SelectionList, opening : Char | Pattern, closing : Char | Pattern = opening,
                       mode : SelectMode = SelectMode::Replace, *, inner : Bool = false,
                       side : ObjectSide = ObjectSide::Both) : Array(String)
  buffer = list.buffer
  list.reselect(mode) { |sel| Selectors.surrounding(buffer, sel, opening, closing, inner: inner, side: side) }
  list.contents
end

# :ditto:
private def surrounded(text : String, opening : Char | Pattern, closing : Char | Pattern = opening,
                       mode : SelectMode = SelectMode::Replace, *, inner : Bool = false,
                       side : ObjectSide = ObjectSide::Both) : Array(String)
  surrounded(marked_list(text), opening, closing, mode, inner: inner, side: side)
end

# Returns the object around byte *column* of *text*, as Kakoune's unit test does.
private def surrounding_text(text : String, column : Int32, opening : String, closing : String, *,
                             inner : Bool = false, side : ObjectSide = ObjectSide::Both) : String?
  buffer = Buffer.new(text)
  found = Selectors.surrounding(buffer, Selection.new(Coord.new(0, column)),
    Pattern.new("\\Q#{opening}"), Pattern.new("\\Q#{closing}"), inner: inner, side: side)
  found.try { |sel| buffer.string(sel.to_range) }
end

private def whole(text : String) : SelectionList
  buffer = Buffer.new(text)
  SelectionList.new(buffer, Selection.new(Coord.new, buffer.back_coord))
end

private def nested_surrounded(text : String, opening : Char | Pattern, closing : Char | Pattern = opening, *,
                              inner : Bool = false, count : Int32 = 1) : Array(String)
  list = whole(text)
  list.set(Selectors.nested_surroundings(list, opening, closing, inner: inner, count: count))
  list.contents
end

private def selected_matches(list : SelectionList, pattern : Pattern, group : Int32 = 0) : Array(String)
  list.set(Selectors.matches(list, pattern, group: group))
  list.contents
end

private def split_contents(list : SelectionList, pattern : Pattern, group : Int32 = 0) : Array(String)
  list.set(Selectors.split(list, pattern, group: group))
  list.contents
end

private def lines_list(text : String) : SelectionList
  buffer = Buffer.new(text)
  selections = Array.new(buffer.line_count.to_i) { |line| Selection.new(Coord.new(line), buffer.char_prev(Coord.new(line + 1))) }
  SelectionList.new(buffer, selections)
end

describe SelectionList do
  describe "#search" do
    it "selects the next match" do
      list = marked_list("foo %(bar) baz\n")
      list.search(Pattern.new("[a-z]+"))
      list.contents.should eq ["baz"]
    end

    it "extends to the next match" do
      list = marked_list("foo %(bar) baz\n")
      list.search(Pattern.new("[a-z]+"), extend: true)
      list.contents.should eq ["bar baz"]
    end

    it "selects the previous match backward" do
      list = marked_list("foo %(bar) baz\n")
      list.search(Pattern.new("[a-z]+"), backward: true)
      list.contents.should eq ["foo"]
    end

    it "extends to the previous match backward" do
      list = marked_list("foo %(bar) baz\n")
      list.search(Pattern.new("[a-z]+"), extend: true, backward: true)
      list.contents.should eq ["foo b"]
    end

    it "selects the rightmost match backward" do
      list = marked_list("ababa%(b)\n")
      list.search(Pattern.new("(ab|baba)"), backward: true)
      list.contents.should eq ["baba"]
      list = marked_list("abcdefg%(h)\n")
      list.search(Pattern.new("..."), backward: true)
      list.contents.should eq ["efg"]
    end

    it "repeats count times" do
      list = marked_list("foo %(bar) baz qux\n")
      list.search(Pattern.new("[a-z]+"), count: 2)
      list.contents.should eq ["qux"]
    end

    it "wraps around the buffer" do
      list = marked_list("foo %(bar)\n")
      list.search(Pattern.new("[a-z]+"))
      list.contents.should eq ["foo"]
    end

    it "keeps the groups of the match" do
      list = marked_list("%(x) foo=bar\n")
      list.search(Pattern.new(%q((\w+)=(\w+))))
      list.main.captures.to_a.should eq ["foo=bar", "foo", "bar"]
    end

    it "drops extended selections that wrap" do
      buffer = Buffer.new("1\n2\n3\n4\n")
      list = SelectionList.new(buffer, [sel(0, 0), sel(1, 0), sel(2, 0)])
      list.search(Pattern.new("3"), extend: true)
      list.describe.should eq "2.1,3.1 1.1,3.1"
    end

    it "drops extended selections that wrap backward" do
      buffer = Buffer.new("1\n1\n1\n1\n")
      list = SelectionList.new(buffer, [sel(0, 0), sel(1, 0), sel(2, 0), sel(3, 0)], main_index: 0)
      list.search(Pattern.new("1"), extend: true, backward: true)
      list.describe.should eq "2.1,1.1 3.1,2.1 4.1,3.1"
    end

    it "raises when every extended selection wraps" do
      list = marked_list("1\n%(2)\n")
      expect_raises(NoSelectionsError, "All selections wrapped") do
        list.search(Pattern.new("1"), extend: true)
      end
      list.contents.should eq ["2"]
    end

    it "raises without a match" do
      list = marked_list("%(foo)\n")
      expect_raises(NoSelectionsError, "no matches found: 'x'") { list.search(Pattern.new("x")) }
      list.contents.should eq ["foo"]
    end
  end

  describe "#search_next" do
    it "replaces the main selection with the next match" do
      list = marked_list("%(foo) bar\n")
      list.search_next(Pattern.new("[a-z]+")).should be_false
      list.contents.should eq ["bar"]
    end

    it "adds the next match" do
      list = marked_list("%(foo) bar\n")
      list.search_next(Pattern.new("[a-z]+"), append: true)
      list.contents.should eq ["foo", "bar"]
      list.main.should eq Selection.new(Coord.new(0, 4), Coord.new(0, 6), captures: ["bar"])
    end

    it "moves only the main selection" do
      list = marked_list("%(a) %(b) c d\n")
      list.search_next(Pattern.new("[a-z]"))
      list.contents.should eq ["a", "c"]
    end

    it "returns whether the search wrapped" do
      list = marked_list("foo %(bar)\n")
      list.search_next(Pattern.new("[a-z]+")).should be_true
      list.contents.should eq ["foo"]
    end
  end

  describe "#keep_matching" do
    it "keeps the selections that match" do
      list = lines_list("foo\nrha\nbar\n")
      list.keep_matching(Pattern.new("foo|bar"))
      list.contents.should eq ["foo\n", "bar\n"]
    end

    it "keeps the selections that do not match when inverted" do
      list = lines_list("foo\nrha\nbar\n")
      list.keep_matching(Pattern.new("foo|bar"), invert: true)
      list.contents.should eq ["rha\n"]
    end

    it "matches anchors against the selection" do
      list = marked_list("a%(bc)\n")
      list.keep_matching(Pattern.new(%q(\Ab)))
      list.contents.should eq ["bc"]
      list = marked_list("a%(bc)\n")
      expect_raises(NoSelectionsError) { list.keep_matching(Pattern.new(%q(^b))) }
    end

    it "raises when no selection is kept" do
      list = lines_list("foo\n")
      expect_raises(NoSelectionsError, "no selections remaining") { list.keep_matching(Pattern.new("x")) }
      list.contents.should eq ["foo\n"]
    end
  end
end

describe Selectors do
  describe ".next_match" do
    it "returns the match after the selection" do
      buffer = Buffer.new("foo bar baz\n")
      found = Selectors.next_match(buffer, sel(0, 4, 0, 6), Pattern.new("[a-z]+")).should_not be_nil
      buffer.string(found.to_range).should eq "baz"
      found.captures.to_a.should eq ["baz"]
    end

    it "returns the match before the selection backward" do
      buffer = Buffer.new("foo bar baz\n")
      found = Selectors.next_match(buffer, sel(0, 4, 0, 6), Pattern.new("[a-z]+"), backward: true)
        .should_not be_nil
      buffer.string(found.to_range).should eq "foo"
      found.cursor.should eq Coord.new(0, 0)
    end

    it "returns nil without a match" do
      Selectors.next_match(Buffer.new("foo\n"), sel(0, 0), Pattern.new("x")).should be_nil
    end
  end

  describe ".surrounding" do
    it "selects the object around the cursor" do
      surrounded("#include <%(f)oo>\n", '<', '>').should eq ["<foo>"]
      surrounded("{\n  \"%(foo)\": \"bar\"\n}\n", '{', '}').should eq ["{\n  \"foo\": \"bar\"\n}"]
      surrounded("[\n  \"%(foo)\"\n]\n", '[', ']').should eq ["[\n  \"foo\"\n]"]
      surrounded("foo(%(b)ar)\n", '(', ')').should eq ["(bar)"]
      surrounded("foo(\"%(b)ar\")\n", '"').should eq ["\"bar\""]
      surrounded("foo('%(b)ar')\n", '\'').should eq ["'bar'"]
      surrounded("echo `%(f)oo`\n", '`').should eq ["`foo`"]
      surrounded("foo(/%(b)ar/)\n", '/').should eq ["/bar/"]
    end

    it "selects the parent object when the selection spans one" do
      surrounded("<foo %(<foo>) >\n", '<', '>').should eq ["<foo <foo> >"]
      surrounded("{\n  \"foo\": %({ \"bar\" })\n}\n", '{', '}').should eq ["{\n  \"foo\": { \"bar\" }\n}"]
      surrounded("[\n  %([\"foo\"])\n]\n", '[', ']').should eq ["[\n  [\"foo\"]\n]"]
      list = SelectionList.new(Buffer.new("(foo(bar))\n"), sel(0, 4, 0, 8))
      surrounded(list, '(', ')').should eq ["(foo(bar))"]
    end

    it "selects the inside of the object" do
      surrounded("#include <%(f)oo>\n", '<', '>', inner: true).should eq ["foo"]
      surrounded("foo(\"%(b)ar\")\n", '"', inner: true).should eq ["bar"]
      surrounded("echo `%(f)oo`\n", '`', inner: true).should eq ["foo"]
      surrounded("foo(%(b)ar)\n", '(', ')', inner: true).should eq ["bar"]
      surrounded("foo('%(b)ar')\n", '\'', inner: true).should eq ["bar"]
      surrounded("foo(/%(b)ar/)\n", '/', inner: true).should eq ["bar"]
    end

    it "raises when every object is empty inside" do
      expect_raises(NoSelectionsError) { surrounded("%({)} {%({)}} {%(}) {{%(})}\n", '{', '}', inner: true) }
      expect_raises(NoSelectionsError) { surrounded("\"\"\n", '{', '}', inner: true) }
    end

    it "selects from the cursor to the end of the object" do
      surrounded("%(x) > y\n", '<', '>', side: :end).should eq ["x >"]
      surrounded("kak unit/test/%({)cmd,in,out}\n", '{', '}', side: :end).should eq ["{cmd,in,out}"]
      surrounded("[1,%(2),3]\n", '[', ']', side: :end).should eq ["2,3]"]
      surrounded("foo(\"%(b)ar\")\n", '"', side: :end).should eq ["bar\""]
      surrounded("`%(f)oo`\n", '`', side: :end).should eq ["foo`"]
      surrounded("foo(%(b)ar)\n", '(', ')', side: :end).should eq ["bar)"]
      surrounded("foo('%(b)ar')\n", '\'', side: :end).should eq ["bar'"]
    end

    it "extends to the end of the object" do
      extending = SelectMode::Extend
      surrounded("#include <%(foo)>\n", '<', '>', extending, side: :end).should eq ["foo>"]
      surrounded("{\n  \"%(foo)\": \"bar\"\n}\n", '{', '}', extending, side: :end).should eq ["foo\": \"bar\"\n}"]
      surrounded("[\n  \"%(foo)\"\n]\n", '[', ']', extending, side: :end).should eq ["foo\"\n]"]
      surrounded("foo(\"%(b)ar\")\n", '"', '"', extending, side: :end).should eq ["bar\""]
      surrounded("echo `%(f)oo`\n", '`', '`', extending, side: :end).should eq ["foo`"]
      surrounded("foo(%(b)ar)\n", '(', ')', extending, side: :end).should eq ["bar)"]
      surrounded("foo('%(b)ar')\n", '\'', '\'', extending, side: :end).should eq ["bar'"]
    end

    it "extends to the end of the parent object" do
      list = marked_list("{\n  \"foo\": { %(bar) }\n}\n")
      surrounded(list, '{', '}', SelectMode::Extend, side: :end)
      surrounded(list, '{', '}', SelectMode::Extend, side: :end).should eq ["bar }\n}"]
    end

    it "selects from the cursor to the start of the object" do
      surrounded("#include <%(f)oo>\n", '<', '>', side: :begin).should eq ["<f"]
      surrounded("{\n  \"%(foo)\": \"bar\"\n}\n", '{', '}', side: :begin).should eq ["{\n  \"foo"]
      surrounded("[\n  \"%(foo)\"\n]\n", '[', ']', side: :begin).should eq ["[\n  \"foo"]
      surrounded("foo(\"%(b)ar\")\n", '"', side: :begin).should eq ["\"b"]
      surrounded("echo `%(f)oo`\n", '`', side: :begin).should eq ["`f"]
      surrounded("foo(%(b)ar)\n", '(', ')', side: :begin).should eq ["(b"]
      surrounded("foo('%(b)ar')\n", '\'', side: :begin).should eq ["'b"]
    end

    it "extends to the start of the object" do
      extending = SelectMode::Extend
      surrounded("#include <%(f)oo>\n", '<', '>', extending, side: :begin).should eq ["<f"]
      surrounded("{\n  \"%(foo)\": \"bar\"\n}\n", '{', '}', extending, side: :begin).should eq ["{\n  \"f"]
      surrounded("[\n  \"%(foo)\"\n]\n", '[', ']', extending, side: :begin).should eq ["[\n  \"f"]
      surrounded("foo(\"%(b)ar\")\n", '"', '"', extending, side: :begin).should eq ["\"b"]
      surrounded("echo `%(f)oo`\n", '`', '`', extending, side: :begin).should eq ["`f"]
      surrounded("foo(%(b)ar)\n", '(', ')', extending, side: :begin).should eq ["(b"]
      surrounded("foo('%(b)ar')\n", '\'', '\'', extending, side: :begin).should eq ["'b"]
    end

    it "selects the object when the cursor is on its start" do
      surrounded("#include %(<)foo>\n", '<', '>').should eq ["<foo>"]
      surrounded("%({)\n  \"foo\": \"bar\"\n}\n", '{', '}').should eq ["{\n  \"foo\": \"bar\"\n}"]
      surrounded("%([)\n  \"foo\"\n]\n", '[', ']').should eq ["[\n  \"foo\"\n]"]
      surrounded("foo(%(\")bar\")\n", '"').should eq ["\"bar\""]
      surrounded("echo %(`)foo`\n", '`').should eq ["`foo`"]
      surrounded("foo(%(')bar')\n", '\'').should eq ["'bar'"]
      surrounded("foo(%(/)bar/)\n", '/').should eq ["/bar/"]
      list = SelectionList.new(Buffer.new("foo(bar)\n"), sel(0, 3))
      surrounded(list, '(', ')').should eq ["(bar)"]
    end

    it "selects the inside when the cursor is on the start" do
      surrounded("#include %(<)foo>\n", '<', '>', inner: true).should eq ["foo"]
      surrounded("foo(%(\")bar\")\n", '"', inner: true).should eq ["bar"]
      surrounded("echo %(`)foo`\n", '`', inner: true).should eq ["foo"]
      surrounded("foo(%(')bar')\n", '\'', inner: true).should eq ["bar"]
      list = SelectionList.new(Buffer.new("foo(bar)\n"), sel(0, 3))
      surrounded(list, '(', ')', inner: true).should eq ["bar"]
    end

    it "selects the parent start when the cursor is on a start" do
      surrounded("<foo %(<)bar> >\n", '<', '>', side: :begin).should eq ["<foo <"]
      surrounded("{\n  %({) \"foo\": \"bar\" }\n}\n", '{', '}', side: :begin).should eq ["{\n  {"]
      surrounded("[\n  %([)\"foo\"]\n]\n", '[', ']', side: :begin).should eq ["[\n  ["]
      list = SelectionList.new(Buffer.new("(foo(bar))\n"), sel(0, 4))
      surrounded(list, '(', ')', side: :begin).should eq ["(foo("]
    end

    it "selects the object when the cursor is on its end" do
      surrounded("#include <foo%(>)\n", '<', '>').should eq ["<foo>"]
      surrounded("{\n  \"foo\": \"bar\"\n%(})\n", '{', '}').should eq ["{\n  \"foo\": \"bar\"\n}"]
      surrounded("[\n  \"foo\"\n%(])\n", '[', ']').should eq ["[\n  \"foo\"\n]"]
      list = SelectionList.new(Buffer.new("foo(bar)\n"), sel(0, 7))
      surrounded(list, '(', ')').should eq ["(bar)"]
    end

    it "selects the inside when the cursor is on the end" do
      surrounded("#include <foo%(>)\n", '<', '>', inner: true).should eq ["foo"]
      list = SelectionList.new(Buffer.new("foo(bar)\n"), sel(0, 7))
      surrounded(list, '(', ')', inner: true).should eq ["bar"]
    end

    it "selects the parent end when the cursor is on an end" do
      surrounded("<foo <bar%(>) >\n", '<', '>', side: :end).should eq ["> >"]
      surrounded("{\n  { \"foo\": \"bar\" %(})\n}\n", '{', '}', side: :end).should eq ["}\n}"]
      surrounded("[\n  [\"foo\"%(])\n]\n", '[', ']', side: :end).should eq ["]\n]"]
      list = SelectionList.new(Buffer.new("(foo(bar))\n"), sel(0, 8))
      surrounded(list, '(', ')', side: :end).should eq ["))"]
    end

    it "selects the object count levels out" do
      buffer = Buffer.new("((a))\n")
      found = Selectors.surrounding(buffer, sel(0, 2), '(', ')', count: 2).should_not be_nil
      buffer.string(found.to_range).should eq "((a))"
      Selectors.surrounding(buffer, sel(0, 2), '(', ')', count: 3).should be_nil
    end

    it "matches patterns as delimiters" do
      surrounding_text(BRACKET_TEXT, 13, "{", "}").should eq "{ baz[] }"
      surrounding_text(BRACKET_TEXT, 13, "[", "]", inner: true).should eq "bar { baz[] }"
      surrounding_text(BRACKET_TEXT, 5, "[", "]").should eq "[bar { baz[] }]"
      surrounding_text(BRACKET_TEXT, 10, "{", "}").should eq "{ baz[] }"
      surrounding_text(BRACKET_TEXT, 16, "[", "]", inner: true).should be_nil
      surrounding_text(BRACKET_TEXT, 18, "[", "]").should eq "[bar { baz[] }]"
      surrounding_text(BRACKET_TEXT, 6, "[", "]", side: :begin).should eq "[b"
      surrounding_text("[*][] foo", 6, "[", "]", side: :begin).should be_nil
      surrounding_text("begin foo begin bar end end", 6, "begin", "end").should eq "begin foo begin bar end end"
      surrounding_text("begin foo begin bar end end", 22, "begin", "end").should eq "begin bar end"
    end

    it "orients the selection toward the moved end" do
      buffer = Buffer.new("foo(bar)\n")
      Selectors.surrounding(buffer, sel(0, 5), '(', ')', side: :begin).should eq sel(0, 5, 0, 3)
      Selectors.surrounding(buffer, sel(0, 5), '(', ')', side: :end).should eq sel(0, 5, 0, 7)
    end

    it "takes patterns" do
      Selectors.surrounding(Buffer.new("(a)\n"), sel(0, 1), Pattern.new(%q<\(>), Pattern.new(%q<\)>)).should eq sel(0, 0, 0, 2)
    end
  end

  describe ".nested_surroundings" do
    it "selects the nested objects" do
      text = "{ foo }{ bar } {} { foo { bar } baz } } { { qux } }\n"
      nested_surrounded(text, '{', '}').should eq ["{ foo }", "{ bar }", "{}", "{ foo { bar } baz }", "{ qux }"]
    end

    it "selects the inside of the nested objects" do
      text = "{ foo }{ bar } {} { foo { bar } baz } } { { qux } }\n"
      nested_surrounded(text, '{', '}', inner: true).should eq [" foo ", " bar ", " foo { bar } baz ", " qux "]
    end

    it "selects objects between equal delimiters" do
      text = "\"foo\"\"bar\" \"\" \"foo\" \"qux\n"
      nested_surrounded(text, '"').should eq ["\"foo\"", "\"bar\"", "\"\"", "\"foo\"", "\"qux\n"]
      nested_surrounded(text, '"', inner: true).should eq ["foo", "bar", "foo", "qux\n"]
    end

    it "selects the objects count levels deep" do
      nested_surrounded("(a (b) (c (d)))\n", '(', ')', count: 2).should eq ["(b)", "(c (d))"]
    end

    it "matches patterns as delimiters" do
      nested_surrounded("begin a end begin b end\n", Pattern.new("begin"), Pattern.new("end"), inner: true)
        .should eq [" a ", " b "]
    end

    it "raises when there are no objects" do
      expect_raises(NoSelectionsError, "nothing selected") { nested_surrounded("foo\n", '{', '}') }
    end
  end

  describe ".matches" do
    it "selects the matches inside the selections" do
      selected_matches(marked_list("%(foo bar)\n"), Pattern.new("foo")).should eq ["foo"]
      selected_matches(marked_list("%(foo) bar %(baz qux)\n"), Pattern.new(%q(\w+))).should eq ["foo", "baz", "qux"]
    end

    it "selects a group of the matches" do
      selected_matches(marked_list("%(a=1 b=2)\n"), Pattern.new(%q((\w)=(\d))), 2).should eq ["1", "2"]
    end

    it "keeps the groups of each match" do
      list = marked_list("%(foo bar)\n")
      selections = Selectors.matches(list, Pattern.new(%q((\w)(\w+))))
      selections.map(&.captures.to_a).should eq [["foo", "f", "oo"], ["bar", "b", "ar"]]
    end

    it "orients the matches like the selection" do
      list = SelectionList.new(Buffer.new("foo bar\n"), sel(0, 6, 0, 0))
      Selectors.matches(list, Pattern.new(%q(\w+))).should eq [
        Selection.new(Coord.new(0, 2), Coord.new(0, 0), captures: ["foo"]),
        Selection.new(Coord.new(0, 6), Coord.new(0, 4), captures: ["bar"]),
      ]
    end

    it "selects a character for each empty match before the end of a selection" do
      selected_matches(marked_list("%(ab)c\n"), Pattern.new("x*")).should eq ["a", "b"]
      selected_matches(marked_list("%(ab)\n"), Pattern.new("b|$")).should eq ["b"]
    end

    it "raises on an invalid group" do
      expect_raises(ArgumentError, "invalid capture number") do
        Selectors.matches(marked_list("%(foo)\n"), Pattern.new("(f)oo"), group: 2)
      end
    end

    it "raises without a match" do
      expect_raises(NoSelectionsError, "nothing selected") do
        Selectors.matches(marked_list("%(foo)\n"), Pattern.new("x"))
      end
    end
  end

  describe ".split" do
    it "splits the selections on the matches" do
      split_contents(marked_list("%(foo bar baz)\n"), Pattern.new(" ")).should eq ["foo", "bar", "baz"]
      split_contents(whole("foo bar baz\n"), Pattern.new(%q(\w+))).should eq [" ", " ", "\n"]
    end

    it "splits on a group of the matches" do
      split_contents(marked_list("%(a1b2c)\n"), Pattern.new(%q([ab](\d))), 1).should eq ["a", "b", "c"]
    end

    it "keeps the selection without a match" do
      split_contents(marked_list("%(foo)\n"), Pattern.new(",")).should eq ["foo"]
    end

    it "raises on an invalid group" do
      expect_raises(ArgumentError, "invalid capture number") do
        Selectors.split(marked_list("%(foo)\n"), Pattern.new("o"), group: 1)
      end
    end

    it "raises when nothing is left" do
      expect_raises(NoSelectionsError, "nothing selected") do
        Selectors.split(marked_list("%(foo)\n"), Pattern.new("foo"))
      end
    end
  end
end
