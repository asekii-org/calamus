require "../spec_helper"
require "../../src/calamus/treesitter"
require "treesitter/fixture"

private JSON = TreeSitter::Fixture.language("json")

private def json_tree(text : String) : {Buffer, SyntaxParser, SyntaxTree}
  buffer = Buffer.new(text)
  parser = SyntaxParser.new(JSON)
  {buffer, parser, parser.parse(buffer).not_nil!}
end

describe Calamus::Coord do
  it "converts to and from tree-sitter points" do
    coord = Coord.new(3, 7)
    coord.to_point.should eq(TreeSitter::Point.new(3, 7))
    Coord.new(TreeSitter::Point.new(3, 7)).should eq(coord)
  end
end

describe Calamus::SyntaxNode do
  it "positions nodes by coordinates" do
    _, _, tree = json_tree(%({"a": [1, 2],\n "b": null}\n))
    root = tree.root
    root.type.should eq("document")
    root.range.should eq(Coord.new(0, 0)...Coord.new(2, 0))
    number = tree.node(Coord.new(0, 7)).not_nil!
    number.type.should eq("number")
    number.text.should eq("1")
    number.begin.should eq(Coord.new(0, 7))
    number.end.should eq(Coord.new(0, 8))
    number.includes?(Coord.new(0, 7)).should be_true
    number.includes?(Coord.new(0, 8)).should be_false
  end

  it "selects its text inclusively" do
    _, _, tree = json_tree(%({"a": [1, 22]}\n))
    number = tree.node(Coord.new(0, 10)).not_nil!
    number.selection.anchor.should eq(Coord.new(0, 10))
    number.selection.cursor.should eq(Coord.new(0, 11))
    tree.root.selection.cursor.should eq(Coord.new(0, 14))
  end

  it "navigates parents, children, fields and siblings" do
    _, _, tree = json_tree(%({"a": [1, 2]}\n))
    array = tree.node(Coord.new(0, 7)).not_nil!.parent.not_nil!
    array.type.should eq("array")
    array.field_name.should eq("value")
    array.children.map(&.type).should eq(["[", "number", ",", "number", "]"])
    array.children(named: true).map(&.text).should eq(["1", "2"])
    array.child_count.should eq(5)
    array.named_child_count.should eq(2)
    array.named_child(1).not_nil!.text.should eq("2")
    first = array.named_child(0).not_nil!
    first.next_sibling.not_nil!.type.should eq(",")
    first.next_sibling(named: true).not_nil!.text.should eq("2")
    array.named_child(1).not_nil!.previous_sibling(named: true).should eq(first)
    pair = array.parent.not_nil!
    pair.field("key").not_nil!.text.should eq(%("a"))
    tree.root.field_name.should be_nil
  end

  it "finds descendants spanning a range" do
    _, _, tree = json_tree(%({"a": [1, 2]}\n))
    tree.node(Coord.new(0, 7), Coord.new(0, 10)).not_nil!.type.should eq("array")
    tree.node(Coord.new(0, 1), named: true).not_nil!.type.should eq("string")
    types = [] of String
    tree.node(Coord.new(0, 7), Coord.new(0, 10)).not_nil!.each_descendant { |node| types << node.type }
    types.should eq(["array", "[", "number", ",", "number", "]"])
  end

  it "compares by node and tree" do
    buffer, parser, tree = json_tree(%([1]\n))
    tree.node(Coord.new(0, 1)).should eq(tree.node(Coord.new(0, 1)))
    other = parser.parse(buffer).not_nil!
    other.node(Coord.new(0, 1)).should_not eq(tree.node(Coord.new(0, 1)))
  end
end

describe Calamus::SyntaxParser do
  it "parses every line without an old tree" do
    _, _, tree = json_tree(%([1,\n2]\n))
    tree.changed_lines.should eq([LineCount.new(0)...LineCount.new(2)])
    tree.current?.should be_true
  end

  it "parses incrementally from an old tree" do
    buffer, parser, tree = json_tree(%({"a": [1, 2],\n "b": null}\n))
    buffer.insert(Coord.new(0, 7), "0, ")
    tree.current?.should be_false
    updated = parser.parse(buffer, tree).not_nil!
    updated.root.text.should eq(%({"a": [0, 1, 2],\n "b": null}\n))
    updated.changed_lines.should eq([LineCount.new(0)...LineCount.new(1)])
    updated.timestamp.should eq(buffer.timestamp)
    tree.root.text.should eq(%({"a": [1, 2],\n "b": null}\n))
  end

  it "reports lines whose syntax changed beyond the edit" do
    buffer, parser, tree = json_tree(%([1,\n2,\n3]\n))
    buffer.insert(Coord.new(0, 1), %("))
    updated = parser.parse(buffer, tree).not_nil!
    updated.changed_lines.first.begin.should eq(LineCount.new(0))
    updated.root.has_error?.should be_true
  end

  it "moves an old tree to the current text without parsing" do
    buffer, _, tree = json_tree(%([1,\n2]\n))
    buffer.insert(Coord.new(0, 0), "\n")
    edited = tree.edited
    edited.current?.should be_true
    edited.changed_lines.should eq([LineCount.new(0)...LineCount.new(1)])
    edited.node(Coord.new(2, 0)).not_nil!.text.should eq("2")
    edited.edited.should be(edited)
  end

  it "parses only the given ranges" do
    buffer = Buffer.new("xx [1] yy\n")
    tree = SyntaxParser.new(JSON).parse(buffer, ranges: [Coord.new(0, 3)...Coord.new(0, 6)]).not_nil!
    tree.root.has_error?.should be_false
    tree.root.begin.should eq(Coord.new(0, 3))
    tree.node(Coord.new(0, 4)).not_nil!.type.should eq("number")
  end

  it "returns nil when the timeout elapses" do
    buffer = Buffer.new("[" + "1, " * 200_000 + "1]\n")
    SyntaxParser.new(JSON).parse(buffer, timeout: Time::Span.zero).should be_nil
  end

  it "raises for a tree of another buffer" do
    _, parser, tree = json_tree("[1]\n")
    expect_raises(ArgumentError, "syntax tree belongs to another buffer") do
      parser.parse(Buffer.new("[2]\n"), tree)
    end
  end
end

describe Calamus::SyntaxQuery do
  it "yields captures and matches with their nodes" do
    _, _, tree = json_tree(%({"a": 1,\n "b": [2]}\n))
    query = SyntaxQuery.new(JSON, %q[(pair key: (string) @key value: (_) @value) (number) @number])
    query.capture_names.should eq(["key", "value", "number"])
    captures = [] of {String, String}
    query.each_capture(tree.root) { |capture| captures << {capture.name, capture.node.text} }
    captures.should eq([{"key", %("a")}, {"value", "1"}, {"number", "1"}, {"key", %("b")}, {"value", "[2]"}, {"number", "2"}])
    keys = [] of String
    query.each_match(tree.root) { |match| match["key"].try { |key| keys << key.text } }
    keys.should eq([%("a"), %("b")])
  end

  it "limits captures to lines" do
    _, _, tree = json_tree(%([1,\n2,\n3]\n))
    query = SyntaxQuery.new(JSON, "(number) @number")
    texts = [] of String
    query.each_capture(tree.root, 1..1) { |capture| texts << capture.node.text }
    texts.should eq(["2"])
    texts.clear
    query.each_capture(tree.root, 1...3) { |capture| texts << capture.node.text }
    texts.should eq(["2", "3"])
  end

  it "evaluates predicates against the parsed text" do
    buffer, _, tree = json_tree(%(["x", "y"]\n))
    buffer.insert(Coord.new(0, 2), "z")
    query = SyntaxQuery.new(JSON, %q[((string_content) @x (#eq? @x "x"))])
    count = 0
    query.each_capture(tree.root) { count += 1 }
    count.should eq(1)
  end

  it "reads properties and raises for invalid queries" do
    query = SyntaxQuery.new(JSON, %q[((number) @n (#set! priority "110"))])
    query.properties(0).should eq({"priority" => "110"})
    expect_raises(TreeSitter::QueryError) { SyntaxQuery.new(JSON, "(nope) @x") }
  end
end
