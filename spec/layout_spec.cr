require "./spec_helper"

private alias MD = Calamus::Markdown

private def rows_of(layout : MD::Layout) : Array(String)
  layout.text.split('\n').map { |row| Calamus::Ansi.strip(row) }
end

private def layout_of(text : String, width = 40, fit = MD::CodeFit::Wrap) : MD::Layout
  MD::Renderer.new(MD.styles("dark"), width, fit: fit).layout(MD.parse(text))
end

# Expects each anchor's row to show the first word of its source line, where that line starts with a plain word.
private def expect_anchored(text : String, width : Int32, fit : MD::CodeFit) : Int32
  layout = layout_of(text, width, fit)
  rows = rows_of(layout)
  lines = text.split('\n')
  checked = 0
  layout.anchors.each_cons_pair { |a, b| (a[0] < b[0] && a[1] < b[1]).should be_true }
  layout.anchors.each do |row, line|
    next unless word = lines[line]?.try(&.match(/\A(?:#+ )?([A-Za-z]{3,})(?= |\z)/)).try(&.[1])
    rows[row].downcase.should contain(word.downcase)
    checked += 1
  end
  checked
end

describe MD::Layout do
  it "locates blocks at every width and code fit" do
    text = "# Title\n\nFirst paragraph that is long enough to wrap at a small width.\nMore of it.\n\n" \
           "- one\n- two\n\n```crystal\nputs \"a long line of code that has to wrap somewhere\"\n```\n\n" \
           "Second paragraph.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n## Last\n\nThird paragraph.\n"
    MD::CodeFit.each do |fit|
      {20, 40, 80, 0}.each do |width|
        expect_anchored(text, width, fit).should eq(5)
      end
    end
  end

  Dir.glob("#{FIXTURES}/{markdown,formats}/*").sort.each do |path|
    next if path.ends_with?(".ans")
    it "locates the blocks of #{File.basename(path)}" do
      text = File.read(path)
      MD::CodeFit.each { |fit| {30, 80}.each { |width| expect_anchored(text, width, fit) } }
    end
  end

  it "maps rows and lines between anchors" do
    layout = MD::Layout.new("", anchors: [{2, 0}, {6, 8}, {10, 10}])
    {0, 2, 4, 6, 8, 12}.map { |row| layout.line_at(row) }.should eq({0, 0, 4, 8, 9, 12})
    {0, 4, 8, 9, 10, 12}.map { |line| layout.row_at(line) }.should eq({2, 4, 6, 8, 10, 12})
  end

  it "maps rows one to one without anchors" do
    layout = MD::Layout.new("")
    layout.line_at(3).should eq(3)
    layout.row_at(3).should eq(3)
  end
end
