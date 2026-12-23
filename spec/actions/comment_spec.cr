require "../spec_helper"

private def comment_view(text : String, anchor : Coord, cursor : Coord = anchor) : View
  editor = Editor.new
  view = editor.open_view(editor.buffers.create("comment", text))
  view.selections = SelectionList.new(view.buffer, Selection.new(anchor, cursor))
  view
end

describe Actions::ToggleComment do
  it "comments lines at their leftmost indentation and uncomments them" do
    text = "  a\n    b\n\n  c\n"
    view = comment_view(text, Coord.new(0, 0), Coord.new(3, 2))
    view.run(Actions::ToggleComment.new)
    text_of(view.buffer).should eq("  # a\n  #   b\n\n  # c\n")
    view.run(Actions::ToggleComment.new)
    text_of(view.buffer).should eq(text)
  end

  it "comments every line when one is not commented" do
    view = comment_view("# a\nb\n", Coord.new(0, 0), Coord.new(1, 0))
    view.run(Actions::ToggleComment.new)
    text_of(view.buffer).should eq("# # a\n# b\n")
  end

  it "comments blank lines when no line has text" do
    view = comment_view("  \n\n", Coord.new(0, 0), Coord.new(1, 0))
    view.run(Actions::ToggleComment.new)
    text_of(view.buffer).should eq("#   \n# \n")
  end

  it "uses the comment_line option" do
    view = comment_view("a\n", Coord.new(0, 0))
    view.buffer[Options::COMMENT_LINE] = "//"
    view.run(Actions::ToggleComment.new)
    text_of(view.buffer).should eq("// a\n")
    view.run(Actions::ToggleComment.new)
    text_of(view.buffer).should eq("a\n")
  end

  it "comments selections with block comments" do
    view = comment_view("a b c\n", Coord.new(0, 2))
    view.buffer[Options::COMMENT_BLOCK_BEGIN] = "/*"
    view.buffer[Options::COMMENT_BLOCK_END] = "*/"
    view.run(Actions::ToggleComment.new(block: true))
    text_of(view.buffer).should eq("a /*b*/ c\n")
    view.selections.main.should eq(Selection.new(Coord.new(0, 4)))
    view.selections = SelectionList.new(view.buffer, Selection.new(Coord.new(0, 2), Coord.new(0, 6)))
    view.run(Actions::ToggleComment.new(block: true))
    text_of(view.buffer).should eq("a b c\n")
  end

  it "uncomments only the wrapped selections, before trailing newlines" do
    view = comment_view("/*a*/\nb\n", Coord.new(0, 0), Coord.new(0, 5))
    view.buffer[Options::COMMENT_BLOCK_BEGIN] = "/*"
    view.buffer[Options::COMMENT_BLOCK_END] = "*/"
    view.selections = SelectionList.new(view.buffer, [Selection.new(Coord.new(0, 0), Coord.new(0, 5)), Selection.new(Coord.new(1, 0))])
    view.run(Actions::ToggleComment.new(block: true))
    text_of(view.buffer).should eq("a\nb\n")
  end

  it "raises when the options are empty" do
    view = comment_view("a\n", Coord.new(0, 0))
    view.buffer[Options::COMMENT_LINE] = ""
    expect_raises(ActionError, "The 'comment_line' option is empty, could not comment the line") do
      view.run(Actions::ToggleComment.new)
    end
    expect_raises(ActionError, "The 'comment_block' options are empty, could not comment the selection") do
      view.run(Actions::ToggleComment.new(block: true))
    end
  end
end
