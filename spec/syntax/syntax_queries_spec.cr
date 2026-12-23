require "../spec_helper"
require "../../src/calamus/syntax"
require "treesitter/fixture"
require "file_utils"

private QUERIES_ROOT = begin
  root = File.tempname("calamus-syntax-new-queries")
  {
    "spec-new/highlights.scm" => <<-SCM,
      (string) @string
      ((string_content) @variable (#is-not? local))
      ((string_content) @variable.parameter (#is? local))
      (number) @number
      ((number) @number.low @number.high (#set! @number.low priority 90))
      SCM
    "spec-new/locals.scm" => <<-SCM,
      (object) @local.scope
      (pair key: (string (string_content) @local.definition.key))
      (pair value: (string (string_content) @local.reference))
      SCM
    "spec-new/textobjects.scm" => <<-SCM,
      ((array "[" . (_) @_start (_) @_end . "]") (#make-range! "items.inner" @_start @_end))
      (array) @items.outer
      SCM
    "spec-new/injections.scm" => <<-SCM,
      ((pair key: (string (string_content) @_key) value: (string (string_content) @injection.content))
        (#eq? @_key "self")
        (#set! injection.self))
      ((pair key: (string (string_content) @_key) value: (string (string_content) @injection.content))
        (#eq? @_key "parent")
        (#set! injection.parent))
      ((pair key: (string (string_content) @_key) value: (string (string_content) @injection.content))
        (#eq? @_key "off")
        (#set! injection.language "spec-new")
        (#offset! @injection.content 0 1 0 -1))
      ((pair key: (string (string_content) @_key) value: (string (string_content) @injection.content))
        (#eq? @_key "alias")
        (#set! injection.language "SpecAlias"))
      SCM
  }.each do |path, text|
    full = File.join(root, path)
    Dir.mkdir_p(File.dirname(full))
    File.write(full, text)
  end
  Spec.after_suite { FileUtils.rm_rf(root) }
  root
end

SyntaxLanguage.register(SyntaxLanguage.new("spec-new", TreeSitter::Fixture.language("json"), [QueryDirectory.new(QUERIES_ROOT)]))

private def new_buffer(text : String) : Buffer
  buffer = Buffer.new(text)
  buffer[Options::FILETYPE] = "spec-new"
  buffer
end

private def new_runs(highlights : Array(Highlight)) : Array({Int32, Int32, String})
  highlights.map { |highlight| {highlight.range.begin.column.to_i, highlight.range.end.column.to_i, highlight.name} }
end

private def layer_ranges(syntax : Syntax) : Array(Array({Int32, Int32}))
  result = [] of Array({Int32, Int32})
  syntax.each_layer do |layer|
    result << layer.ranges.map { |range| {range.begin.column.to_i, range.end.column.to_i} }
  end
  result
end

describe "Syntax query features" do
  it "limits patterns to local or non-local nodes" do
    syntax = new_buffer(%({"a": "a", "b": "z"}\n)).syntax.not_nil!
    new_runs(syntax.highlights(0...1)).should eq([
      {1, 2, "string"}, {2, 3, "variable.parameter"}, {3, 4, "string"},
      {6, 7, "string"}, {7, 8, "variable.parameter"}, {8, 9, "string"},
      {11, 12, "string"}, {12, 13, "variable.parameter"}, {13, 14, "string"},
      {16, 17, "string"}, {17, 18, "variable"}, {18, 19, "string"},
    ])
  end

  it "applies a capture's own priority to that capture only" do
    syntax = new_buffer("[1]\n").syntax.not_nil!
    new_runs(syntax.highlights(0...1)).should eq([{1, 2, "number.high"}])
  end

  it "makes text objects with #make-range!" do
    syntax = new_buffer("[1, 2, 3]\n").syntax.not_nil!
    syntax.text_objects("items", inner: true).should eq([Coord.new(0, 1)...Coord.new(0, 8)])
    syntax.text_objects("items").should eq([Coord.new(0, 0)...Coord.new(0, 9)])
  end

  it "injects the language itself, the parent language and offset content" do
    syntax = new_buffer(%({"self": "[1]", "off": "x[2]x"}\n)).syntax.not_nil!
    layer_ranges(syntax).should eq([[] of {Int32, Int32}, [{10, 13}], [{25, 28}]])
    parent = new_buffer(%({"parent": "[1]"}\n)).syntax.not_nil!
    layer_ranges(parent).should eq([[] of {Int32, Int32}, [{12, 15}]])
  end

  it "resolves injected language names through language configurations" do
    previous = SyntaxLanguage.configurations
    SyntaxLanguage.configurations = TreeSitter::LanguageConfiguration.parse(
      %({"grammars": [{"name": "spec-new", "scope": "source.spec", "injection-regex": "^specalias$"}]}), "/")
    begin
      syntax = new_buffer(%({"alias": "[1]"}\n)).syntax.not_nil!
      layer_ranges(syntax).should eq([[] of {Int32, Int32}, [{11, 14}]])
      SyntaxLanguage.for_injection(" SpecAlias ").not_nil!.name.should eq("spec-new")
    ensure
      SyntaxLanguage.configurations = previous
    end
    SyntaxLanguage.for_injection("SpecAlias").should be_nil
    SyntaxLanguage.for_injection("SPEC-NEW").not_nil!.name.should eq("spec-new")
  end
end
