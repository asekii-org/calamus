require "./spec_helper"

alias Language = Calamus::Markdown::Language

describe "Calamus::Markdown.detect" do
  {
    "# Title\n\ntext\n"                             => Language::Markdown,
    "Title\n=====\n\ntext\n"                        => Language::Markdown,
    "Title\n-----\n\n* a\n"                         => Language::Markdown,
    "a\n\n~~~\ncode\n~~~\n"                         => Language::Markdown,
    "Use `x` and :smile: here.\n"                   => Language::Markdown,
    "Title\n*****\n\ntext\n"                        => Language::RestructuredText,
    "=====\nTitle\n=====\n\ntext\n"                 => Language::RestructuredText,
    "text\n\n.. note:: careful\n"                   => Language::RestructuredText,
    "See :ref:`thing`.\n"                           => Language::RestructuredText,
    "Run this::\n\n  make\n"                        => Language::RestructuredText,
    "News\n~~~~\n\n- item\n"                        => Language::RestructuredText,
    ".TH LS 1\n.SH NAME\nls\n"                      => Language::Man,
    ".\\\" comment\n.de Sp\n..\n.TH X 1\n"          => Language::Man,
    ".Dd December 21, 2026\n.Dt X 1\n"              => Language::Man,
    "= Guide\n\ntext\n"                             => Language::AsciiDoc,
    ":toc:\n\n== Section\n"                         => Language::AsciiDoc,
    "text\n\n[source,ruby]\n----\nx\n----\n"        => Language::AsciiDoc,
    "# Title\n\n== not adoc\n"                      => Language::Markdown,
    ".so man1/other.1\n"                            => Language::Markdown,
    ":sparkles: Features\n\n## Added\n\n- **x**\n"  => Language::Markdown,
    ":tada: Released\n"                             => Language::Markdown,
    ":toc: left\n\n# Not adoc\n"                    => Language::Markdown,
    "Run\n~~~\nmake\n~~~\n"                         => Language::Markdown,
    "Title\n~~~~~\n\ntext\n\nMore\n~~~~\n\nend\n"   => Language::RestructuredText,
    "== Conduct\n\nRead https://a.b/c[the code].\n" => Language::AsciiDoc,
    "=== stage one\nok\n=== stage two\nok\n"        => Language::Markdown,
    "====\nAVERAGE TIME\n" + "=" * 60 + "\n"        => Language::Markdown,
  }.each do |input, language|
    it "reads #{input.inspect} as #{language}" do
      Calamus::Markdown.detect(input).should eq(language)
    end
  end

  it "reads input that is not UTF-8" do
    Calamus::Markdown.detect("# hi \xff\n").should eq(Language::Markdown)
    Calamus::Markdown.markdown("# hi \xff\n", "notty").should contain("hi")
  end
end

describe "Calamus::Markdown.markdown" do
  Dir.glob("#{FIXTURES}/formats/sample.*").reject(&.ends_with?(".ans")).sort.each do |path|
    %w(notty dark).each do |theme|
      it "renders #{File.basename(path)} in #{theme}" do
        Calamus::Markdown.markdown(File.read(path), theme).should eq(File.read("#{path}.#{theme}.ans"))
      end
    end
  end

  it "letters and numbers reStructuredText enumerations" do
    Calamus::Markdown.enumerate(28, DocUtil::Enumerator::LowerAlpha).should eq("ab")
    Calamus::Markdown.enumerate(1994, DocUtil::Enumerator::UpperRoman).should eq("MCMXCIV")
  end
end

describe "Calamus::Markdown.document?" do
  {
    "# Changelog\n\n## [1.0.0]\n\n- add things\n"                      => true,
    "Read [the guide](https://example.com) and **this**.\n"            => true,
    "Intro\n\n```sh\nmake\n```\n"                                      => true,
    "| a | b |\n|---|---|\n| 1 | 2 |\n\nTable above, *see* it.\n"      => true,
    "Title\n*****\n\ntext\n"                                           => true,
    ".TH LS 1\n.SH NAME\nls\n"                                         => true,
    "= Guide\n\ntext\n"                                                => true,
    "just a line of text\n"                                            => false,
    "# TODO\n"                                                         => false,
    "\e[1mstyled\e[m [a](https://b.c) **x**\n"                         => false,
    "#!/bin/sh\n# Section\n\n- [x](https://a.b)\n"                     => false,
    "{\"text\": \"# Title\\n\\n- item\"}\n"                            => false,
    "<!DOCTYPE html>\n<h1>x</h1>\n\n- [a](https://b.c)\n"              => false,
    "diff --git a/x b/x\n--- a/x\n+++ b/x\n"                           => false,
    "# Settings\n\nname: x\nlist:\n  - a\n  - b\nkey: `v`\nother: 1\n" => false,
    "# Helpers\n\nimport os\n\ndef f(x):\n    return `x`\n\n- y\n"     => false,
    "Notes\n=====\n\n- one\n- two\n"                                   => true,
    "text before\n" + "-" * 70 + "\n\n1. item\n"                       => false,
    ("captured 1/9\n" * 20) + "## Report\n\n| a | b |\n|---|---|\n"    => false,
  }.each do |input, document|
    it "#{document ? "renders" : "keeps"} #{input.inspect}" do
      Calamus::Markdown.document?(input).should eq(document)
    end
  end
end
