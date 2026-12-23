require "../spec_helper"
require "../../src/calamus/syntax"
require "treesitter/fixture"
require "file_utils"

private SYNTAX_QUERIES = begin
  root = File.tempname("calamus-syntax-queries")
  {
    "spec-json/highlights.scm" => <<-SCM,
      (number) @number
      (string) @string
      (escape_sequence) @string.escape
      (pair key: (string) @variable.member)
      ((null) @constant (#set! priority 90))
      (null) @constant.builtin
      SCM
    "spec-json/injections.scm" => <<-SCM,
      ((pair key: (string (string_content) @_key) value: (string (string_content) @injection.content))
        (#eq? @_key "json")
        (#set! injection.language "spec-json"))
      ((pair key: (string (string_content) @_key) value: (string (string_content) @injection.content))
        (#eq? @_key "all")
        (#set! injection.language "spec-json")
        (#set! injection.combined))
      SCM
    "spec-json/locals.scm" => <<-SCM,
      (object) @local.scope
      (pair key: (string (string_content) @local.definition.key))
      (pair value: (string (string_content) @local.reference))
      SCM
    "spec-json/folds.scm" => <<-SCM,
      [(object) (array)] @fold
      SCM
    "spec-json/textobjects.scm" => <<-SCM,
      (pair) @pair.outer
      (pair value: (_) @pair.inner)
      (array (number) @numbers.outer "," (number) @numbers.outer)
      SCM
    "spec-helix/textobjects.scm" => <<-SCM,
      (pair) @pair.around
      (pair value: (_) @pair.inside)
      SCM
    "spec-helix/locals.scm" => <<-SCM,
      ((object) @local.scope (#set! local.scope-inherits false))
      (pair key: (string (string_content) @local.definition))
      (pair value: (string (string_content) @local.reference))
      SCM
    "spec-json/indents.scm" => <<-SCM,
      [(object) (array)] @indent.begin
      ["}" "]"] @indent.branch @indent.end
      SCM
    "spec-legacy/indents.scm" => <<-SCM,
      [(object) (array)] @indent
      ["}" "]"] @branch @indent_end
      SCM
    "spec-helix/indents.scm" => <<-SCM,
      [(object) (array)] @indent
      ["}" "]"] @outdent
      SCM
    "spec-align/indents.scm" => <<-SCM,
      (array) @indent.align (#set! indent.open_delimiter "[")
      SCM
    "spec-tags/tags.scm" => <<-SCM,
      ((comment)* @doc . (pair key: (string) @name) @definition.function
        (#select-adjacent! @doc @name) (#strip! @doc "^//\\s*"))
      (pair value: (string) @name) @reference.call
      SCM
    "spec-tags/diagnostics.scm" => <<-SCM,
      ((null) @diagnostic.hint (#set! message "null value"))
      SCM
    "spec-helix/highlights.scm" => <<-SCM,
      (number) @constant.numeric
      (number) @number.second
      SCM
  }.each do |path, text|
    full = File.join(root, path)
    Dir.mkdir_p(File.dirname(full))
    File.write(full, text)
  end
  Spec.after_suite { FileUtils.rm_rf(root) }
  root
end

SyntaxLanguage.register(SyntaxLanguage.new("spec-json", TreeSitter::Fixture.language("json"), [QueryDirectory.new(SYNTAX_QUERIES)]))
SyntaxLanguage.register(SyntaxLanguage.new("spec-legacy", TreeSitter::Fixture.language("json"), [QueryDirectory.new(SYNTAX_QUERIES)]))
SyntaxLanguage.register(SyntaxLanguage.new("spec-align", TreeSitter::Fixture.language("json"), [QueryDirectory.new(SYNTAX_QUERIES)]))
SyntaxLanguage.register(SyntaxLanguage.new("spec-tags", TreeSitter::Fixture.language("json"), [QueryDirectory.new(SYNTAX_QUERIES)]))
SyntaxLanguage.register(SyntaxLanguage.new("spec-bare", TreeSitter::Fixture.language("json"), [] of QueryDirectory))
SyntaxLanguage.register(SyntaxLanguage.new("spec-helix", TreeSitter::Fixture.language("json"),
  [QueryDirectory.new(SYNTAX_QUERIES, :helix)]))

private def json_buffer(text : String, filetype = "spec-json") : Buffer
  buffer = Buffer.new(text)
  buffer[Options::FILETYPE] = filetype
  buffer
end

private def runs(highlights : Array(Highlight)) : Array({Int32, Int32, Int32, Int32, String})
  highlights.map do |highlight|
    range = highlight.range
    {range.begin.line.to_i, range.begin.column.to_i, range.end.line.to_i, range.end.column.to_i, highlight.name}
  end
end

describe "Buffer#syntax" do
  it "is nil without a filetype or grammar" do
    Buffer.new("[]\n").syntax.should be_nil
    json_buffer("[]\n", "no-such-language-spec").syntax.should be_nil
  end

  it "parses on access and follows edits" do
    buffer = json_buffer("[1, 2]\n")
    syntax = buffer.syntax.not_nil!
    syntax.current?.should be_true
    syntax.tree.not_nil!.root.type.should eq("document")
    syntax.node(Coord.new(0, 4)).not_nil!.type.should eq("number")
    buffer.insert(Coord.new(0, 1), "null, ")
    syntax.current?.should be_false
    buffer.syntax.should be(syntax)
    syntax.current?.should be_true
    syntax.node(Coord.new(0, 1), named: true).not_nil!.type.should eq("null")
  end

  it "fires LanguageChange and SyntaxUpdate" do
    buffer = json_buffer("[1]\n[2]\n[3]\n")
    events = [] of String
    buffer.hooks.on(LanguageChange) { |event| events << "language #{event.language.try &.name}" }
    buffer.hooks.on(SyntaxUpdate) { |event| events << "update #{event.lines}" }
    buffer.syntax
    buffer.syntax
    buffer.insert(Coord.new(1, 1), "5")
    buffer.syntax
    buffer[Options::FILETYPE] = nil
    buffer.syntax.should be_nil
    events.should eq(["language spec-json", "update [0...3]", "update [1...2]", "language "])
  end

  it "keeps edited trees after a timeout and parses again after the next edit" do
    buffer = json_buffer("[1]\n")
    buffer.syntax
    buffer[Options::PARSE_TIMEOUT] = Time::Span.zero
    buffer.insert(Coord.new(0, 0), "[2]\n")
    syntax = buffer.syntax.not_nil!
    syntax.current?.should be_false
    syntax.tree.not_nil!.timestamp.should eq(buffer.timestamp)
    syntax.node(Coord.new(1, 1)).not_nil!.type.should eq("number")
    buffer[Options::PARSE_TIMEOUT] = nil
    lines = [] of Array(Range(LineCount, LineCount))
    buffer.hooks.on(SyntaxUpdate) { |event| lines << event.lines }
    buffer.syntax
    syntax.current?.should be_true
    lines.should eq([[LineCount.new(0)...LineCount.new(2)]])
  end

  it "injects languages into layers" do
    buffer = json_buffer(%({"json": "[1, 2]", "x": "[3]"}\n))
    syntax = buffer.syntax.not_nil!
    root = syntax.root.not_nil!
    root.layers.size.should eq(1)
    layer = root.layers.first
    layer.depth.should eq(1)
    layer.ranges.should eq([Coord.new(0, 10)...Coord.new(0, 16)])
    syntax.layer(Coord.new(0, 11)).should be(layer)
    syntax.layer(Coord.new(0, 24)).should be(root)
    syntax.node(Coord.new(0, 11)).not_nil!.type.should eq("number")
    syntax.node(Coord.new(0, 26)).not_nil!.type.should eq("string_content")
    layers = [] of Int32
    syntax.each_layer { |each| layers << each.depth }
    layers.should eq([0, 1])
  end

  it "combines injections of a pattern into one layer" do
    buffer = json_buffer(%({"all": "[1,", "all": "2]"}\n))
    layer = buffer.syntax.not_nil!.root.not_nil!.layers.first
    layer.ranges.should eq([Coord.new(0, 9)...Coord.new(0, 12), Coord.new(0, 23)...Coord.new(0, 25)])
    layer.tree.root.has_error?.should be_false
  end

  it "reparses injections after edits" do
    buffer = json_buffer(%({"json": "[1]"}\n))
    syntax = buffer.syntax.not_nil!
    buffer.insert(Coord.new(0, 11), ", null")
    buffer.syntax
    layer = syntax.root.not_nil!.layers.first
    layer.ranges.should eq([Coord.new(0, 10)...Coord.new(0, 19)])
    syntax.node(Coord.new(0, 14)).not_nil!.type.should eq("null")
  end
end

describe "Syntax#highlights" do
  it "returns disjoint runs, innermost and prioritized captures winning" do
    buffer = json_buffer(%({"a": "x\\ny", "b": null}\n[1]\n))
    syntax = buffer.syntax.not_nil!
    runs(syntax.highlights(0..1)).should eq([
      {0, 1, 0, 4, "variable.member"},
      {0, 6, 0, 8, "string"},
      {0, 8, 0, 10, "string.escape"},
      {0, 10, 0, 12, "string"},
      {0, 14, 0, 17, "variable.member"},
      {0, 19, 0, 23, "constant.builtin"},
      {1, 1, 1, 2, "number"},
    ])
  end

  it "ranks Helix patterns first wins" do
    buffer = json_buffer("[1]\n", "spec-helix")
    runs(buffer.syntax.not_nil!.highlights(0...1)).should eq([{0, 1, 0, 2, "number"}])
  end

  it "highlights injected layers above their parents" do
    buffer = json_buffer(%({"json": "[1]"}\n))
    runs(buffer.syntax.not_nil!.highlights(0...1)).should eq([
      {0, 1, 0, 7, "variable.member"},
      {0, 9, 0, 11, "string"},
      {0, 11, 0, 12, "number"},
      {0, 12, 0, 14, "string"},
    ])
  end

  it "splits runs at line ends and clamps line ranges" do
    buffer = json_buffer("[1,\n2]\n")
    syntax = buffer.syntax.not_nil!
    runs(syntax.highlights(0...5)).should eq([{0, 1, 0, 2, "number"}, {1, 0, 1, 1, "number"}])
    runs(syntax.highlights(1..1)).should eq([{1, 0, 1, 1, "number"}])
    syntax.highlights(5...9).should be_empty
  end

  it "follows edits" do
    buffer = json_buffer("[1]\n[2]\n")
    syntax = buffer.syntax.not_nil!
    syntax.highlights(0...2)
    buffer.insert(Coord.new(1, 1), "null, ")
    buffer.insert(Coord.new(0, 0), "[]\n")
    buffer.syntax
    runs(syntax.highlights(0...3)).should eq([{1, 1, 1, 2, "number"}, {2, 1, 2, 5, "constant.builtin"}, {2, 7, 2, 8, "number"}])
    buffer.erase(Coord.new(0, 0)...Coord.new(1, 0))
    buffer.syntax
    runs(syntax.highlights(0...2)).should eq([{0, 1, 0, 2, "number"}, {1, 1, 1, 5, "constant.builtin"}, {1, 7, 1, 8, "number"}])
  end
end

private LOCALS_TEXT = %({"a": 1, "b": {"a": "a", "c": "b"}, "x": "a"}\n)

private def begins(nodes : Array(SyntaxNode)?) : Array(Int32)?
  nodes.try &.map(&.begin.column.to_i)
end

describe "Syntax locals" do
  it "finds the definitions and references of a symbol" do
    syntax = json_buffer(LOCALS_TEXT).syntax.not_nil!
    begins(syntax.references(Coord.new(0, 21))).should eq([16, 21])
    begins(syntax.references(Coord.new(0, 16))).should eq([16, 21])
    begins(syntax.references(Coord.new(0, 42))).should eq([2, 42])
    begins(syntax.references(Coord.new(0, 31))).should eq([10, 31])
    syntax.references(Coord.new(0, 6)).should be_nil
    definition = syntax.definition(Coord.new(0, 31)).not_nil!
    definition.node.begin.should eq(Coord.new(0, 10))
    definition.name.should eq("b")
    definition.kind.should eq("key")
  end

  it "joins the definitions of a name in one scope" do
    syntax = json_buffer(%({"a": 1, "a": 2, "b": "a"}\n)).syntax.not_nil!
    {2, 10, 23}.each { |column| begins(syntax.references(Coord.new(0, column))).should eq([2, 10, 23]) }
    syntax.definition(Coord.new(0, 10)).not_nil!.node.begin.should eq(Coord.new(0, 2))
  end

  it "finds no symbol just after one" do
    syntax = json_buffer(LOCALS_TEXT).syntax.not_nil!
    syntax.references(Coord.new(0, 3)).should be_nil
    syntax.definition(Coord.new(0, 3)).should be_nil
  end

  it "lists the definitions seen at a position, innermost first" do
    syntax = json_buffer(LOCALS_TEXT).syntax.not_nil!
    syntax.definitions(Coord.new(0, 21)).map(&.name).should eq(["a", "c", "b", "x"])
    syntax.definitions(Coord.new(0, 42)).map(&.name).should eq(["a", "b", "x"])
  end

  it "stops at scopes that do not inherit" do
    syntax = json_buffer(LOCALS_TEXT, "spec-helix").syntax.not_nil!
    begins(syntax.references(Coord.new(0, 31))).should eq([31])
    syntax.definition(Coord.new(0, 31)).should be_nil
    syntax.definition(Coord.new(0, 21)).not_nil!.kind.should be_nil
  end

  it "follows edits" do
    buffer = json_buffer(LOCALS_TEXT)
    syntax = buffer.syntax.not_nil!
    syntax.references(Coord.new(0, 42))
    buffer.insert(Coord.new(0, 1), %("z": "a", ))
    buffer.syntax
    begins(syntax.references(Coord.new(0, 7))).should eq([12, 7, 52].sort)
  end
end

describe Completers::Locals do
  it "completes the local definitions seen at the cursor" do
    editor = Editor.new
    view = editor.open_view(editor.buffers.create("locals", %({"apple": 1, "b": {"apricot": "ap"}}\n)))
    view.buffer[Options::FILETYPE] = "spec-json"
    view.selections = SelectionList.new(view.buffer, Selection.new(Coord.new(0, 33)))
    completion = Completers::Locals.new.complete(view).not_nil!
    completion.candidates.map(&.text).should eq(["apricot", "apple"])
    completion.candidates.map(&.info).should eq(["key", "key"])
    completion.range.should eq(Coord.new(0, 31)...Coord.new(0, 33))
  end

  it "completes nothing without syntax or word" do
    editor = Editor.new
    view = editor.open_view(editor.buffers.create("plain", "ab\n"))
    view.selections = SelectionList.new(view.buffer, Selection.new(Coord.new(0, 2)))
    Completers::Locals.new.complete(view).should be_nil
  end
end

describe "Syntax#folds" do
  it "folds multi-line nodes, outer first" do
    buffer = json_buffer("{\n  \"a\": [\n    1\n  ],\n  \"b\": [2]\n}\n")
    buffer.syntax.not_nil!.folds.should eq([LineCount.new(0)...LineCount.new(6), LineCount.new(1)...LineCount.new(4)])
  end
end

private NODES_TEXT = %({"a": [1, 2], "b": null}\n)

private def node_view(text : String, anchor : Int32, cursor : Int32 = anchor, filetype = "spec-json") : View
  editor = Editor.new
  view = editor.open_view(editor.buffers.create("nodes", text))
  view.buffer[Options::FILETYPE] = filetype
  view.selections = SelectionList.new(view.buffer, Selection.new(Coord.new(0, anchor), Coord.new(0, cursor)))
  view
end

private def spans(view : View) : Array({Int32, Int32})
  view.selections.map { |sel| {sel.anchor.column.to_i, sel.cursor.column.to_i} }
end

describe "Syntax node navigation" do
  it "climbs from injected layers" do
    syntax = json_buffer(%({"json": "[1]"}\n)).syntax.not_nil!
    syntax.layers(Coord.new(0, 11)).map(&.depth).should eq([1, 0])
    node = syntax.enclosing_node(Coord.new(0, 11), Coord.new(0, 12), named: true).not_nil!
    node.type.should eq("array")
    node = syntax.enclosing_node(node.begin, node.end, named: true).not_nil!
    {node.type, node.begin, node.end}.should eq({"string", Coord.new(0, 9), Coord.new(0, 14)})
  end

  it "finds child and sibling nodes" do
    syntax = json_buffer(NODES_TEXT).syntax.not_nil!
    syntax.child_nodes(Coord.new(0, 6), Coord.new(0, 12), named: true).map(&.text).should eq(["1", "2"])
    syntax.child_nodes(Coord.new(0, 6), Coord.new(0, 12)).map(&.text).should eq(["[", "1", ",", "2", "]"])
    syntax.child_nodes(Coord.new(0, 0), Coord.new(0, 5), named: true).map(&.text).should eq([%("a": [1, 2])])
    syntax.child_nodes(Coord.new(0, 0), Coord.new(0, 1), named: true).map(&.text).should eq([%("a": [1, 2]), %("b": null)])
    syntax.sibling_node(Coord.new(0, 7), named: true).not_nil!.text.should eq("2")
    syntax.sibling_node(Coord.new(0, 7)).not_nil!.text.should eq(",")
    syntax.sibling_node(Coord.new(0, 10), named: true).not_nil!.text.should eq(%("b": null))
    syntax.sibling_node(Coord.new(0, 10), backward: true, named: true).not_nil!.text.should eq("1")
  end

  it "finds text objects, uniting the nodes of a capture" do
    syntax = json_buffer(NODES_TEXT).syntax.not_nil!
    syntax.text_objects("pair").should eq([Coord.new(0, 1)...Coord.new(0, 12), Coord.new(0, 14)...Coord.new(0, 23)])
    syntax.text_objects("pair", inner: true).should eq([Coord.new(0, 6)...Coord.new(0, 12), Coord.new(0, 19)...Coord.new(0, 23)])
    syntax.text_objects("numbers").should eq([Coord.new(0, 7)...Coord.new(0, 11)])
    json_buffer(NODES_TEXT, "spec-helix").syntax.not_nil!.text_objects("pair", inner: true).size.should eq(2)
  end

  it "finds text objects and folds again after an edit" do
    buffer = json_buffer(NODES_TEXT)
    syntax = buffer.syntax.not_nil!
    syntax.text_objects("pair").size.should eq(2)
    syntax.folds.should be_empty
    buffer.insert(Coord.new(0, 1), %("c": 3, ))
    syntax = buffer.syntax.not_nil!
    syntax.text_objects("pair").size.should eq(3)
    buffer.insert(Coord.new(0, 1), "\n")
    buffer.syntax.not_nil!.folds.should eq([LineCount.new(0)...LineCount.new(2)])
  end
end

describe "Syntax actions" do
  it "selects nodes" do
    view = node_view(NODES_TEXT, 20)
    view.run(Actions::SelectNode.new)
    spans(view).should eq([{19, 22}])
    view = node_view(NODES_TEXT, 22, 19)
    view.run(Actions::SelectNode.new)
    spans(view).should eq([{22, 19}])
  end

  it "expands and shrinks back through the steps" do
    view = node_view(NODES_TEXT, 7)
    view.run(Actions::ExpandNode.new)
    spans(view).should eq([{6, 11}])
    view.run(Actions::ExpandNode.new(count: 2))
    spans(view).should eq([{0, 23}])
    view.run(Actions::ShrinkNode.new)
    spans(view).should eq([{1, 11}])
    view.run(Actions::ShrinkNode.new(count: 2))
    spans(view).should eq([{7, 7}])
    view.run(Actions::ShrinkNode.new)
    spans(view).should eq([{7, 7}])
  end

  it "shrinks to the first child without expansion steps" do
    view = node_view(NODES_TEXT, 0, 23)
    view.run(Actions::ShrinkNode.new)
    spans(view).should eq([{1, 11}])
    view.run(Actions::ExpandNode.new)
    spans(view).should eq([{0, 23}])
    view.run(Actions::MoveCursor.new(:left))
    view.run(Actions::ShrinkNode.new)
    spans(view).should eq([{22, 22}])
  end

  it "selects siblings" do
    view = node_view(NODES_TEXT, 7)
    view.run(Actions::SelectSibling.new(count: 2))
    spans(view).should eq([{14, 22}])
    view.run(Actions::SelectSibling.new(backward: true))
    spans(view).should eq([{1, 11}])
    view.run(Actions::SelectSibling.new(extend: true))
    spans(view).should eq([{1, 22}])
  end

  it "selects children" do
    view = node_view(NODES_TEXT, 6, 11)
    view.run(Actions::SelectChildren.new)
    spans(view).should eq([{7, 7}, {10, 10}])
    view.selections.main_index.should eq(0)
    view.run(Actions::SelectChildren.new)
    spans(view).should eq([{7, 7}, {10, 10}])
  end

  it "selects text objects" do
    view = node_view(NODES_TEXT, 20)
    view.run(Actions::SelectTextObject.new("pair"))
    spans(view).should eq([{14, 22}])
    view = node_view(NODES_TEXT, 20)
    view.run(Actions::SelectTextObject.new("pair", inner: true))
    spans(view).should eq([{19, 22}])
    view = node_view(NODES_TEXT, 0)
    expect_raises(NoSelectionsError) { view.run(Actions::SelectTextObject.new("pair")) }
    spans(view).should eq([{0, 0}])
  end

  it "goes to text objects" do
    view = node_view(NODES_TEXT, 0)
    view.run(Actions::GotoTextObject.new("pair"))
    spans(view).should eq([{1, 11}])
    view.run(Actions::GotoTextObject.new("pair"))
    spans(view).should eq([{14, 22}])
    view.run(Actions::GotoTextObject.new("pair"))
    spans(view).should eq([{14, 22}])
    view.run(Actions::GotoTextObject.new("pair", backward: true))
    spans(view).should eq([{1, 11}])
    view = node_view(NODES_TEXT, 0)
    view.run(Actions::GotoTextObject.new("pair", count: 2))
    spans(view).should eq([{14, 22}])
  end

  it "selects references" do
    view = node_view(LOCALS_TEXT, 21)
    view.run(Actions::SelectReferences.new)
    spans(view).should eq([{16, 16}, {21, 21}])
    view.selections.main_index.should eq(1)
    view = node_view(LOCALS_TEXT, 0)
    expect_raises(ActionError, "no symbol under the cursor") { view.run(Actions::SelectReferences.new) }
  end

  it "raises without syntax" do
    view = node_view(NODES_TEXT, 0, filetype: "no-such-language-spec")
    expect_raises(ActionError, "no syntax tree for this buffer") { view.run(Actions::SelectNode.new) }
  end
end

private INDENT_TEXT = <<-JSON
  {
  "a": [
  1,
  2
  ],
  "b": {
  "c": null

  }
  }

  JSON

private def indents(filetype : String, width = 2) : Array(Int32?)
  buffer = json_buffer(INDENT_TEXT, filetype)
  syntax = buffer.syntax.not_nil!
  (0...buffer.line_count.to_i).map { |row| syntax.indent(row, width: width) }
end

describe "Syntax AST edits" do
  it "swaps nodes with their siblings" do
    view = node_view(NODES_TEXT, 7)
    view.run(Actions::SwapNode.new)
    text_of(view.buffer).should eq(%({"a": [2, 1], "b": null}\n))
    spans(view).should eq([{10, 10}])
    view.run(Actions::SwapNode.new(backward: true))
    text_of(view.buffer).should eq(NODES_TEXT)
    spans(view).should eq([{7, 7}])
  end

  it "swaps whole nodes, keeping the selection direction" do
    view = node_view(NODES_TEXT, 11, 1)
    view.run(Actions::SwapNode.new)
    text_of(view.buffer).should eq(%({"b": null, "a": [1, 2]}\n))
    spans(view).should eq([{22, 12}])
  end

  it "swaps the nearest ancestor with a sibling" do
    view = node_view(NODES_TEXT, 10)
    view.run(Actions::SwapNode.new)
    text_of(view.buffer).should eq(%({"b": null, "a": [1, 2]}\n))
    spans(view).should eq([{12, 22}])
  end

  it "leaves selections without a sibling to follow the edits" do
    view = node_view(NODES_TEXT, 7)
    view.selections = SelectionList.new(view.buffer, [Selection.new(Coord.new(0, 7)), Selection.new(Coord.new(0, 23))])
    view.run(Actions::SwapNode.new)
    text_of(view.buffer).should eq(%({"a": [2, 1], "b": null}\n))
    spans(view).should eq([{10, 10}, {23, 23}])
  end

  it "raises nodes over their parents" do
    view = node_view(NODES_TEXT, 7)
    view.run(Actions::RaiseNode.new)
    text_of(view.buffer).should eq(%({"a": 1, "b": null}\n))
    spans(view).should eq([{6, 6}])
  end

  it "deletes nodes into a register" do
    view = node_view(NODES_TEXT, 20)
    view.run(Actions::DeleteNode.new)
    text_of(view.buffer).should eq(%({"a": [1, 2], "b": }\n))
    view.editor.registers['"'].to_a.should eq(["null"])
  end

  it "finds the bracket the tree pairs" do
    buffer = json_buffer(NODES_TEXT)
    {6 => 11, 11 => 6, 7 => 11, 0 => 23, 2 => 23}.each do |cursor, found|
      Selectors.matching_node(buffer, Selection.new(Coord.new(0, cursor))).should eq(Selection.new(Coord.new(0, found)))
    end
    buffer = json_buffer(%({"a": "}"}\n))
    Selectors.matching_node(buffer, Selection.new(Coord.new(0, 0))).should eq(Selection.new(Coord.new(0, 9)))
    Selectors.matching_node(Buffer.new(NODES_TEXT), Selection.new(Coord.new(0, 6))).should be_nil
  end

  it "selects matching brackets" do
    view = node_view(NODES_TEXT, 6)
    view.run(Actions::SelectMatchingNode.new)
    spans(view).should eq([{11, 11}])
    view.run(Actions::SelectMatchingNode.new(extend: true))
    spans(view).should eq([{11, 6}])
  end
end

describe "Syntax indentation" do
  it "follows nvim-treesitter's rules" do
    indents("spec-json").should eq([0, 2, 4, 4, 2, 2, 4, 4, 2, 0])
  end

  it "reads legacy nvim-treesitter names" do
    indents("spec-legacy").should eq(indents("spec-json"))
  end

  it "follows Helix's rules" do
    indents("spec-helix").should eq([0, 2, 4, 4, 2, 2, 4, 4, 2, 0])
  end

  it "aligns to delimiters by display width" do
    syntax = json_buffer(%({"日本": [1,\n2]}\n), "spec-align").syntax.not_nil!
    syntax.indent(1).should eq(10)
  end

  it "is nil without an indents query" do
    indents("spec-bare").should eq([nil] * 10)
  end

  it "reindents the selected lines" do
    editor = Editor.new
    view = editor.open_view(editor.buffers.create("indent", INDENT_TEXT))
    view.buffer[Options::FILETYPE] = "spec-json"
    view.buffer[Options::INDENTWIDTH] = 2
    view.selections = SelectionList.new(view.buffer, Selection.new(Coord.new(0, 0), Coord.new(8, 0)))
    view.run(Actions::IndentByTree.new)
    text_of(view.buffer).should eq(<<-JSON)
      {
        "a": [
          1,
          2
        ],
        "b": {
          "c": null

        }
      }

      JSON
    view.run(Actions::Undo.new)
    text_of(view.buffer).should eq(INDENT_TEXT)
  end

  it "indents with tabs and indents empty lines on request" do
    editor = Editor.new
    view = editor.open_view(editor.buffers.create("indent", INDENT_TEXT))
    view.buffer[Options::FILETYPE] = "spec-helix"
    view.buffer[Options::INDENTWIDTH] = 0
    view.buffer[Options::TABSTOP] = 4
    view.selections = SelectionList.new(view.buffer, Selection.new(Coord.new(6, 0), Coord.new(7, 0)))
    view.run(Actions::IndentByTree.new(empty_lines: true))
    view.buffer.string(Coord.new(6, 0)...Coord.new(8, 0)).should eq(%(\t\t"c": null\n\t\t\n))
  end
end

private def tags_buffer(editor : Editor, name : String, text : String) : Buffer
  buffer = editor.buffers.create(name, text)
  buffer[Options::FILETYPE] = "spec-tags"
  buffer
end

private def span(range : Range(Coord, Coord)) : {Int32, Int32, Int32, Int32}
  {range.begin.line.to_i, range.begin.column.to_i, range.end.line.to_i, range.end.column.to_i}
end

describe "Syntax#diagnostics" do
  it "reports syntax errors and diagnostics query captures" do
    buffer = json_buffer(%({"a": [1 2], "b": null}\n), "spec-tags")
    diagnostics = buffer.syntax.not_nil!.diagnostics
    diagnostics.last.should eq(SyntaxDiagnostic.new(Coord.new(0, 18)...Coord.new(0, 22), :hint, "null value"))
    diagnostics.first.severity.should eq(TreeSitter::Diagnostic::Severity::Error)
    buffer.syntax.not_nil!.diagnostics(syntax_errors: nil).map(&.message).should eq(["null value"])
  end
end

describe "Syntax#symbols" do
  it "lists the locals definitions without a tags query" do
    symbols = json_buffer(%({"a": {"b": "x"}, "c": "y"}\n)).syntax.not_nil!.symbols
    symbols.map { |symbol| {symbol.name, symbol.kind, span(symbol.range)} }
      .should eq([{"a", "key", {0, 1, 0, 4}}, {"b", "key", {0, 7, 0, 10}}, {"c", "key", {0, 18, 0, 21}}])
  end

  it "outlines the tags definitions" do
    symbols = json_buffer(%({"f": "g", "g": 1}\n), "spec-tags").syntax.not_nil!.symbols
    symbols.map { |symbol| {symbol.name, symbol.kind, span(symbol.name_range)} }
      .should eq([{ %("f"), "function", {0, 1, 0, 4} }, { %("g"), "function", {0, 11, 0, 14} }])
  end
end

describe "Syntax#selection_ranges" do
  it "grows from the named node at a position" do
    ranges = json_buffer(%({"a": [1, 2]}\n)).syntax.not_nil!.selection_ranges(Coord.new(0, 7))
    ranges.first(3).map { |range| span(range) }.should eq([{0, 7, 0, 8}, {0, 6, 0, 12}, {0, 1, 0, 12}])
  end
end

describe "Syntax#folds without a folds query" do
  it "folds multi-line named nodes" do
    buffer = json_buffer("{\n  \"a\": [\n    1\n  ]\n}\n", "spec-tags")
    buffer.syntax.not_nil!.folds.should eq([LineCount.new(0)...LineCount.new(5), LineCount.new(1)...LineCount.new(4)])
  end
end

describe SyntaxIndex do
  it "resolves names across buffers and files" do
    root = File.tempname("calamus-index")
    Dir.mkdir_p(root)
    library = File.join(File.realpath(root), "lib.json")
    File.write(library, %({\n  // Adds two numbers.\n  "add": "sub",\n  "sub": 1\n}\n))
    begin
      editor = Editor.new
      SyntaxLanguage.register(SyntaxLanguage["spec-tags"], "json")
      index = editor.syntax_index
      index.roots = [root]
      main = tags_buffer(editor, "main", %({"main": "add", "go": "add"}\n))
      at = Coord.new(0, 10)

      index.definitions(main, at).map { |found| {found.path, span(found.range)} }.should eq([{library, {2, 2, 2, 7}}])
      index.references(main, at).map { |found| {found.path, span(found.range)} }
        .should eq([{"main", {0, 9, 0, 14}}, {"main", {0, 22, 0, 27}}, {library, {2, 2, 2, 7}}])
      index.references(main, at, definitions: false).size.should eq(2)
      index.hover(main, at).map(&.docs).should eq(["Adds two numbers."])
      index.symbols("SB").map { |name, kind, _| {name, kind} }.should eq([{ %("sub"), "function" }])
      index.callers(main, at).map { |call| {call.name, call.calls.map { |found| span(found.range) }} }
        .should eq([{ %("main"), [{0, 9, 0, 14}] }, { %("go"), [{0, 22, 0, 27}] }])
      index.rename_range(main, at).try { |range| span(range) }.should eq({0, 9, 0, 14})
      index.rename(main, at, %("plus")).not_nil!.keys.sort.should eq([library, "main"])

      view = editor.open_view(main)
      view.selections = SelectionList.new(main, Selection.new(at))
      view.run(Actions::GotoDefinition.new)
      view.buffer.path.should eq(library)
      view.selections.describe.should eq("3.3,3.7")
      editor.syntax_index.callees(view.buffer, Coord.new(2, 3)).map { |call| {call.name, span(call.calls[0].range)} }
        .should eq([{ %("sub"), {2, 9, 2, 14} }])

      view.buffer = main
      view.selections = SelectionList.new(main, Selection.new(at))
      view.run(Actions::Rename.new(%("plus")))
      main.to_s.should eq(%({"main": "plus", "go": "plus"}\n))
      editor.buffers[library].to_s.should contain(%("plus": "sub"))
    ensure
      SyntaxLanguage.unregister("json")
      FileUtils.rm_rf(root)
    end
  end

  it "raises when there is no definition" do
    editor = Editor.new
    view = editor.open_view(tags_buffer(editor, "lone", %({"a": "zzz"}\n)))
    view.selections = SelectionList.new(view.buffer, Selection.new(Coord.new(0, 8)))
    expect_raises(ActionError, "no definition found") { view.run(Actions::GotoDefinition.new) }
  end
end

describe "BufferManager#open with syntax" do
  it "sets the filetype from the file name" do
    path = File.tempname("calamus-filetype", ".json")
    File.write(path, "{}\n")
    begin
      editor = Editor.new
      editor.buffers.open(path)[Options::FILETYPE].should eq("json")
    ensure
      File.delete(path)
    end
  end
end
