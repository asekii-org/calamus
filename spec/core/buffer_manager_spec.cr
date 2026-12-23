require "../spec_helper"
require "file_utils"

private def with_directory(&)
  directory = File.tempname("calamus-spec")
  Dir.mkdir(directory)
  begin
    yield File.realpath(directory)
  ensure
    FileUtils.rm_rf(directory)
  end
end

private def record_events(editor : Editor) : Array(String)
  events = [] of String
  editor.hooks.on(BufferCreate) { |event| events << "create #{event.buffer.name}" }
  editor.hooks.on(BufferNewFile) { |event| events << "new #{event.buffer.name}" }
  editor.hooks.on(BufferOpenFile) { |event| events << "open #{event.buffer.name}" }
  editor.hooks.on(BufferClose) { |event| events << "close #{event.buffer.name}" }
  events
end

describe BufferManager do
  it "creates named buffers, oldest first" do
    editor = Editor.new
    a = editor.buffers.create("a", "one\n")
    b = editor.buffers.create("b", read_only: true, undo_enabled: false)
    editor.buffers.to_a.should eq [a, b]
    a.name.should eq "a"
    a.parent.should be editor
    text_of(a).should eq "one\n"
    b.read_only?.should be_true
    b.undo_enabled?.should be_false
  end

  it "fires BufferCreate" do
    editor = Editor.new
    events = record_events(editor)
    editor.buffers.create("a")
    events.should eq ["create a"]
  end

  it "refuses a taken name" do
    editor = Editor.new
    editor.buffers.create("a")
    expect_raises(BufferError, "buffer name is already in use: 'a'") { editor.buffers.create("a") }
  end

  it "finds buffers by name" do
    editor = Editor.new
    a = editor.buffers.create("a")
    editor.buffers["a"].should be a
    editor.buffers["b"]?.should be_nil
    expect_raises(BufferError, "no such buffer 'b'") { editor.buffers["b"] }
  end

  it "opens an existing file" do
    with_directory do |directory|
      path = File.join(directory, "file.txt")
      File.write(path, "text\n")
      editor = Editor.new
      events = record_events(editor)
      buffer = editor.buffers.open(path)
      buffer.name.should eq path
      buffer.path.should eq path
      text_of(buffer).should eq "text\n"
      events.should eq ["create #{path}", "open #{path}"]
    end
  end

  it "opens a missing file as an empty buffer bound to it" do
    with_directory do |directory|
      path = File.join(directory, "new.txt")
      editor = Editor.new
      events = record_events(editor)
      buffer = editor.buffers.open(path)
      buffer.path.should eq path
      text_of(buffer).should eq "\n"
      File.exists?(path).should be_false
      events.should eq ["create #{path}", "new #{path}"]
    end
  end

  it "returns the buffer already bound to a file" do
    with_directory do |directory|
      path = File.join(directory, "file.txt")
      File.write(path, "text\n")
      editor = Editor.new
      buffer = editor.buffers.open(path)
      events = record_events(editor)
      Dir.cd(directory) { editor.buffers.open("file.txt").should be buffer }
      editor.buffers.open(path, read_only: true).should be buffer
      buffer.read_only?.should be_true
      events.should be_empty
      Dir.cd(directory) { editor.buffers["file.txt"].should be buffer }
    end
  end

  it "refuses a file whose path names another buffer" do
    with_directory do |directory|
      path = File.join(directory, "file.txt")
      editor = Editor.new
      editor.buffers.create(path)
      expect_raises(BufferError, "buffer name is already in use") { editor.buffers.open(path) }
    end
  end

  it "renames a buffer" do
    editor = Editor.new
    a = editor.buffers.create("a")
    editor.buffers.create("b")
    editor.buffers.rename(a, "c")
    a.name.should eq "c"
    editor.buffers["c"].should be a
    editor.buffers.rename(a, "c")
    expect_raises(BufferError, "buffer name is already in use: 'b'") { editor.buffers.rename(a, "b") }
  end

  it "deletes a buffer and fires BufferClose" do
    editor = Editor.new
    a = editor.buffers.create("a")
    b = editor.buffers.create("b")
    events = record_events(editor)
    editor.buffers.delete(a)
    editor.buffers.to_a.should eq [b]
    events.should eq ["close a"]
    a.name.should be_nil
    a.parent.should be_nil
  end

  it "refuses buffers it does not manage" do
    editor = Editor.new
    other = Editor.new.buffers.create("a")
    expect_raises(ArgumentError) { editor.buffers.delete(other) }
    expect_raises(ArgumentError) { editor.buffers.rename(Buffer.new(""), "x") }
    deleted = editor.buffers.create("b")
    editor.buffers.delete(deleted)
    expect_raises(ArgumentError) { editor.buffers.delete(deleted) }
  end

  it "runs buffer handlers before deleting them with the buffer" do
    editor = Editor.new
    a = editor.buffers.create("a")
    closed = false
    a.hooks.on(BufferClose) { closed = true }
    editor.buffers.delete(a)
    closed.should be_true
  end

  it "fires all events of an operation before raising handler errors" do
    with_directory do |directory|
      path = File.join(directory, "new.txt")
      editor = Editor.new
      events = record_events(editor)
      editor.hooks.on(BufferCreate) { raise "fail" }
      error = expect_raises(HookError) { editor.buffers.open(path) }
      error.errors.size.should eq 1
      events.should eq ["create #{path}", "new #{path}"]
      editor.buffers[path].path.should eq path
    end
  end
end
