require "../spec_helper"
require "file_utils"
require "../../src/calamus/syntax"
require "treesitter/fixture"

private JSON = TreeSitter::Fixture.language("json")

# Writes *files* (`"<language>/<kind>.scm" => text`) below a new temporary
# directory and yields its path.
private def with_queries(files : Hash(String, String), &)
  root = File.tempname("calamus-queries")
  files.each do |path, text|
    full = File.join(root, path)
    Dir.mkdir_p(File.dirname(full))
    File.write(full, text)
  end
  yield root
ensure
  FileUtils.rm_rf(root) if root
end

private def json_language(directories : Array(QueryDirectory)) : SyntaxLanguage
  SyntaxLanguage.new("json", JSON, directories)
end

describe Calamus::QueryKind do
  it "names query files" do
    QueryKind::Highlights.file_name.should eq("highlights.scm")
    QueryKind::Textobjects.file_name.should eq("textobjects.scm")
  end
end

describe Calamus::SyntaxLanguage do
  it "returns nil without a query file" do
    with_queries({} of String => String) do |root|
      json_language([QueryDirectory.new(root)]).query(:highlights).should be_nil
    end
  end

  it "uses the first file found and appends nvim files that extend it" do
    with_queries({
      "a/json/highlights.scm" => "; extends\n(null) @constant.builtin\n",
      "b/json/highlights.scm" => "(number) @number\n",
      "c/json/highlights.scm" => "(string) @string\n",
      "d/json/highlights.scm" => ";; extends\n(true) @boolean\n",
    }) do |root|
      directories = %w(a b c d).map { |name| QueryDirectory.new(File.join(root, name)) }
      source, convention = json_language(directories).query_source(:highlights).not_nil!
      convention.should eq(QueryConvention::Nvim)
      source.should eq("(number) @number\n\n; extends\n(null) @constant.builtin\n\n;; extends\n(true) @boolean\n")
    end
  end

  it "ignores extends lines in Helix directories" do
    with_queries({
      "h/json/highlights.scm" => "; extends\n(number) @constant.numeric\n",
      "n/json/highlights.scm" => "(string) @string\n",
    }) do |root|
      language = json_language([QueryDirectory.new(File.join(root, "h"), :helix), QueryDirectory.new(File.join(root, "n"))])
      source, convention = language.query_source(:highlights).not_nil!
      convention.should eq(QueryConvention::Helix)
      source.should eq("; extends\n(number) @constant.numeric\n")
    end
  end

  it "prepends inherited languages once" do
    with_queries({
      "json/highlights.scm"  => "; inherits: base,(other)\n(number) @number\n",
      "base/highlights.scm"  => ";; inherits json\n(string) @string\n",
      "other/highlights.scm" => "(null) @constant\n",
    }) do |root|
      source, _ = json_language([QueryDirectory.new(root)]).query_source(:highlights).not_nil!
      source.should eq(";; inherits json\n(string) @string\n\n(null) @constant\n\n; inherits: base,(other)\n(number) @number\n")
    end
  end

  it "compiles queries once and raises for invalid ones" do
    with_queries({"json/highlights.scm" => "(number) @number\n", "json/locals.scm" => "(nope) @x\n"}) do |root|
      language = json_language([QueryDirectory.new(root)])
      query = language.query(:highlights).not_nil!
      language.query(:highlights).should be(query)
      query.kind.should eq(QueryKind::Highlights)
      expect_raises(TreeSitter::QueryError) { language.query(:locals) }
      expect_raises(TreeSitter::QueryError) { language.query(:locals) }
    end
  end

  it "registers languages by name" do
    language = SyntaxLanguage.new("json-spec", JSON, [] of QueryDirectory)
    SyntaxLanguage.register(language, "jsonc-spec")
    SyntaxLanguage["jsonc-spec"].should be(language)
    SyntaxLanguage.unregister("jsonc-spec")
    SyntaxLanguage["no-such-language-spec"]?.should be_nil
    expect_raises(KeyError, "no tree-sitter grammar for language 'no-such-language-spec'") do
      SyntaxLanguage["no-such-language-spec"]
    end
  end
end

describe Calamus::LanguageQuery do
  it "translates Helix and old nvim highlight names" do
    with_queries({"json/highlights.scm" => <<-SCM}) do |root|
      (number) @constant.numeric.integer
      (true) @constant.builtin.boolean
      (pair key: (_) @field)
      (string) @spell
      (null) @_private
      (comment) @comment.line
      SCM
      query = json_language([QueryDirectory.new(root)]).query(:highlights).not_nil!
      query.name("constant.numeric.integer").should eq("number.integer")
      query.name("constant.builtin.boolean").should eq("boolean")
      query.name("field").should eq("variable.member")
      query.name("comment.line").should eq("comment")
      query.name("spell").should be_nil
      query.name("_private").should be_nil
      buffer = Buffer.new(%({"a": 1}\n))
      tree = SyntaxParser.new(JSON).parse(buffer).not_nil!
      names = [] of String
      query.each_capture(tree.root) { |capture| names << capture.name }
      names.should eq(["variable.member", "number.integer"])
    end
  end

  it "translates text objects, locals and injections" do
    with_queries({
      "json/textobjects.scm" => "(pair) @entry.around (pair value: (_) @entry.inside) (array) @array.outer (object) @object.movement\n",
      "json/locals.scm"      => "(object) @scope (pair key: (_) @definition.var) (string) @reference\n",
      "json/injections.scm"  => "((string (string_content) @content) (#set! language \"json\") (#set! combined))\n",
    }) do |root|
      language = json_language([QueryDirectory.new(root)])
      textobjects = language.query(:textobjects).not_nil!
      textobjects.name("entry.around").should eq("entry.outer")
      textobjects.name("entry.inside").should eq("entry.inner")
      textobjects.name("array.outer").should eq("array.outer")
      textobjects.name("object.movement").should be_nil
      locals = language.query(:locals).not_nil!
      locals.name("scope").should eq("local.scope")
      locals.name("definition.var").should eq("local.definition.var")
      locals.name("reference").should eq("local.reference")
      injections = language.query(:injections).not_nil!
      injections.name("content").should eq("injection.content")
      injections.property(0, "injection.language").should eq("json")
      injections.property?(0, "injection.combined").should be_true
      injections.property?(0, "injection.include-children").should be_false
    end
  end

  it "ranks patterns by convention" do
    with_queries({
      "n/json/highlights.scm" => "(number) @a\n((number) @b (#set! priority 90))\n(number) @c\n",
      "h/json/highlights.scm" => "(number) @a\n(number) @b\n",
    }) do |root|
      nvim = json_language([QueryDirectory.new(File.join(root, "n"))]).query(:highlights).not_nil!
      (nvim.rank(2, "c") > nvim.rank(0, "a")).should be_true
      (nvim.rank(0, "a") > nvim.rank(1, "b")).should be_true
      helix = json_language([QueryDirectory.new(File.join(root, "h"), :helix)]).query(:highlights).not_nil!
      (helix.rank(0, "a") > helix.rank(1, "b")).should be_true
    end
  end
end
