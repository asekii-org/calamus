require "../spec_helper"

private def cursor_line(view : View) : Int32
  view.selections.main.cursor.line.to_i
end

private def move(view : View, line : Int) : Nil
  view.selections = SelectionList.new(view.buffer, sel(line, 0))
end

describe Editor do
  it "opens views on its buffers" do
    editor = Editor.new
    buffer = editor.buffers.create("a", "1\n2\n")
    view = editor.open_view(buffer)
    view.editor.should be editor
    view.buffer.should be buffer
    view.parent.should be buffer
    view.selections.to_a.should eq [sel(0, 0)]
    editor.views.to_a.should eq [view]
  end

  it "refuses buffers it does not manage" do
    editor = Editor.new
    expect_raises(ArgumentError) { editor.open_view(Buffer.new("")) }
    expect_raises(ArgumentError) { editor.open_view(Editor.new.buffers.create("a")) }
  end

  it "closes views" do
    editor = Editor.new
    buffer = editor.buffers.create("a")
    first = editor.open_view(buffer)
    second = editor.open_view(buffer)
    editor.close_view(first)
    editor.views.to_a.should eq [second]
  end

  it "shares registers between views" do
    editor = Editor.new
    editor.registers['a'] = ["text"]
    editor.registers['a'].to_a.should eq ["text"]
  end
end

describe View do
  it "sets selections of its buffer" do
    editor = Editor.new
    buffer = editor.buffers.create("a", "1\n2\n")
    view = editor.open_view(buffer)
    move(view, 1)
    cursor_line(view).should eq 1
    view.history.selections.should be view.selections
    other = Buffer.new("x")
    expect_raises(ArgumentError) { view.selections = SelectionList.new(other, sel(0, 0)) }
  end

  it "restores the selections of a buffer when switching back" do
    editor = Editor.new
    a = editor.buffers.create("a", "1\n2\n3\n")
    b = editor.buffers.create("b", "x\n")
    view = editor.open_view(a)
    move(view, 2)
    a_history = view.history
    view.buffer = b
    view.buffer.should be b
    view.parent.should be b
    cursor_line(view).should eq 0
    view.buffer = a
    view.history.should be a_history
    cursor_line(view).should eq 2
  end

  it "moves restored selections through edits made meanwhile" do
    editor = Editor.new
    a = editor.buffers.create("a", "1\n2\n3\n")
    b = editor.buffers.create("b")
    view = editor.open_view(a)
    move(view, 2)
    view.buffer = b
    a.insert(Coord.new(0), "0\n")
    view.buffer = a
    cursor_line(view).should eq 3
  end

  it "keeps selections apart per view" do
    editor = Editor.new
    a = editor.buffers.create("a", "1\n2\n3\n")
    first = editor.open_view(a)
    second = editor.open_view(a)
    move(first, 2)
    cursor_line(second).should eq 0
  end

  it "refuses buffers its editor does not manage" do
    editor = Editor.new
    view = editor.open_view(editor.buffers.create("a"))
    expect_raises(ArgumentError) { view.buffer = Buffer.new("") }
  end

  it "reads options from its buffer after switching" do
    editor = Editor.new
    a = editor.buffers.create("a")
    b = editor.buffers.create("b")
    a[Options::TABSTOP] = 2
    b[Options::TABSTOP] = 3
    view = editor.open_view(a)
    view[Options::TABSTOP].should eq 2
    view.buffer = b
    view[Options::TABSTOP].should eq 3
  end

  it "moves to the previous jump buffer when its buffer is deleted" do
    editor = Editor.new
    a = editor.buffers.create("a")
    b = editor.buffers.create("b")
    c = editor.buffers.create("c")
    view = editor.open_view(b)
    view.jumps.push(view.selections)
    view.buffer = c
    view.jumps.push(view.selections)
    view.buffer = a
    editor.buffers.delete(a)
    view.buffer.should be c
    editor.buffers.delete(c)
    view.buffer.should be b
    view.jumps.jumps.map(&.buffer).should eq [b]
  end

  it "moves to the newest buffer without another jump buffer" do
    editor = Editor.new
    a = editor.buffers.create("a")
    b = editor.buffers.create("b")
    editor.buffers.create("c")
    view = editor.open_view(a)
    view.buffer = b
    editor.buffers.delete(b)
    view.buffer.name.should eq "c"
  end

  it "moves to a new scratch buffer when the last buffer is deleted" do
    editor = Editor.new
    events = [] of String
    editor.hooks.on(BufferCreate) { |event| events << "create #{event.buffer.name}" }
    editor.hooks.on(BufferClose) { |event| events << "close #{event.buffer.name}" }
    a = editor.buffers.create("a")
    view = editor.open_view(a)
    editor.buffers.delete(a)
    view.buffer.name.should eq "*scratch*"
    editor.buffers.map(&.name).should eq ["*scratch*"]
    events.should eq ["create a", "create *scratch*", "close a"]
  end

  it "is left alone by deletions once closed" do
    editor = Editor.new
    a = editor.buffers.create("a")
    editor.buffers.create("b")
    view = editor.open_view(a)
    editor.close_view(view)
    editor.buffers.delete(a)
    view.buffer.should be a
  end
end
