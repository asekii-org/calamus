require "../spec_helper"

private WIDTH = Option(Int32).new("width", 80)
private MODE  = Option(SelectMode).new("mode", SelectMode::Replace)

private record Ping, value : Int32

private def editor_with_view : {Editor, Buffer, View}
  editor = Editor.new
  buffer = editor.buffers.create("main")
  {editor, buffer, editor.open_view(buffer)}
end

describe Option do
  it "keeps its name and default" do
    WIDTH.name.should eq "width"
    WIDTH.default.should eq 80
    WIDTH.to_s.should eq "width"
  end
end

describe Scope do
  it "reads the default where no scope sets an option" do
    editor, buffer, view = editor_with_view
    view[WIDTH].should eq 80
    buffer[Options::TABSTOP].should eq 8
    editor[Options::INDENTWIDTH].should eq 4
  end

  it "inherits values from editor to buffer to view" do
    editor, buffer, view = editor_with_view
    editor[WIDTH] = 72
    view[WIDTH].should eq 72
    buffer[WIDTH] = 60
    view[WIDTH].should eq 60
    editor[WIDTH].should eq 72
    view[WIDTH] = 40
    buffer[WIDTH].should eq 60
    view[WIDTH].should eq 40
  end

  it "stores any value type" do
    editor, _, view = editor_with_view
    editor[MODE] = SelectMode::Append
    view[MODE].should eq SelectMode::Append
    view[Options::EXTRA_WORD_CHARS] = ['-', '_']
    view[Options::EXTRA_WORD_CHARS].to_a.should eq ['-', '_']
  end

  it "unsets a value so the parent's shows" do
    editor, buffer, _ = editor_with_view
    editor[WIDTH] = 72
    buffer[WIDTH] = 60
    buffer.local?(WIDTH).should be_true
    buffer.unset(WIDTH)
    buffer.local?(WIDTH).should be_false
    buffer[WIDTH].should eq 72
  end

  it "reads options of a buffer outside an editor" do
    buffer = Buffer.new("text")
    buffer.parent.should be_nil
    buffer[Options::TABSTOP].should eq 8
    buffer[Options::TABSTOP] = 2
    buffer[Options::TABSTOP].should eq 2
  end

  it "fires OptionChanged in the scope that changed" do
    editor, buffer, view = editor_with_view
    events = [] of {Scope, OptionKey}
    editor.hooks.on(OptionChanged) { |event| events << {event.scope, event.option} }
    buffer[WIDTH] = 60
    view[Options::TABSTOP] = 4
    events.should eq [{buffer.as(Scope), WIDTH.as(OptionKey)}, {view.as(Scope), Options::TABSTOP.as(OptionKey)}]
  end

  it "fires OptionChanged only when the value changes" do
    editor, buffer, _ = editor_with_view
    count = 0
    editor.hooks.on(OptionChanged) { count += 1 }
    editor[WIDTH] = 72
    buffer[WIDTH] = 72
    buffer.unset(WIDTH)
    buffer.unset(WIDTH)
    editor[WIDTH] = 72
    count.should eq 1
  end

  it "does not see a view's handlers from its buffer" do
    _, buffer, view = editor_with_view
    count = 0
    view.hooks.on(OptionChanged) { count += 1 }
    buffer[WIDTH] = 1
    count.should eq 0
    view[WIDTH] = 2
    count.should eq 1
  end
end

describe Hooks do
  it "runs global, then buffer, then view handlers" do
    editor, buffer, view = editor_with_view
    order = [] of String
    view.hooks.on(Ping) { order << "view" }
    buffer.hooks.on(Ping) { order << "buffer" }
    editor.hooks.on(Ping) { order << "editor" }
    view.hooks.run(Ping.new(1))
    order.should eq ["editor", "buffer", "view"]
  end

  it "runs handlers in the order they were added" do
    editor = Editor.new
    order = [] of Int32
    editor.hooks.on(Ping) { order << 1 }
    editor.hooks.on(Ping) { order << 2 }
    editor.hooks.run(Ping.new(0))
    order.should eq [1, 2]
  end

  it "selects handlers by event type" do
    editor = Editor.new
    values = [] of Int32
    editor.hooks.on(Ping) { |event| values << event.value }
    editor.hooks.run(OptionChanged.new(editor, WIDTH))
    editor.hooks.run(Ping.new(7))
    values.should eq [7]
  end

  it "removes a handler added with once after it ran" do
    editor = Editor.new
    count = 0
    editor.hooks.on(Ping, once: true) { count += 1 }
    editor.hooks.run(Ping.new(0))
    editor.hooks.run(Ping.new(0))
    count.should eq 1
  end

  it "keeps a once handler that raised" do
    editor = Editor.new
    count = 0
    editor.hooks.on(Ping, once: true) do
      count += 1
      raise "fail" if count == 1
    end
    expect_raises(HookError) { editor.hooks.run(Ping.new(0)) }
    editor.hooks.run(Ping.new(0))
    editor.hooks.run(Ping.new(0))
    count.should eq 2
  end

  it "removes handlers by group name and pattern" do
    editor = Editor.new
    ran = [] of String
    editor.hooks.on(Ping, group: "lint") { ran << "lint" }
    editor.hooks.on(Ping, group: "lint-extra") { ran << "lint-extra" }
    editor.hooks.on(Ping, group: "fmt") { ran << "fmt" }
    editor.hooks.on(Ping) { ran << "none" }
    editor.hooks.remove("lint")
    editor.hooks.run(Ping.new(0))
    ran.should eq ["lint-extra", "fmt", "none"]
    ran.clear
    editor.hooks.remove(Pattern.new("lint.*|fmt"))
    editor.hooks.run(Ping.new(0))
    ran.should eq ["none"]
  end

  it "skips handlers removed by an earlier handler of the same run" do
    editor = Editor.new
    ran = [] of String
    editor.hooks.on(Ping) { ran << "first"; editor.hooks.remove("later") }
    editor.hooks.on(Ping, group: "later") { ran << "later" }
    editor.hooks.run(Ping.new(0))
    ran.should eq ["first"]
  end

  it "does not run handlers added during the run" do
    editor = Editor.new
    count = 0
    editor.hooks.on(Ping) { editor.hooks.on(Ping) { count += 1 } }
    editor.hooks.run(Ping.new(0))
    count.should eq 0
  end

  it "skips groups matching disabled_hooks" do
    editor, buffer, _ = editor_with_view
    ran = [] of String
    editor.hooks.on(Ping, group: "lint") { ran << "lint" }
    editor.hooks.on(Ping, group: "fmt") { ran << "fmt" }
    editor.hooks.on(Ping) { ran << "none" }
    buffer[Options::DISABLED_HOOKS] = Pattern.new("lint")
    buffer.hooks.run(Ping.new(0))
    ran.should eq ["fmt", "none"]
    ran.clear
    editor.hooks.run(Ping.new(0))
    ran.should eq ["lint", "fmt", "none"]
  end

  it "runs only always handlers inside without_hooks" do
    editor, buffer, view = editor_with_view
    ran = [] of String
    editor.hooks.on(Ping) { ran << "plain" }
    editor.hooks.on(Ping, always: true) { ran << "always" }
    result = buffer.without_hooks do
      view.hooks.run(Ping.new(0))
      :done
    end
    result.should eq :done
    ran.should eq ["always"]
    ran.clear
    editor.hooks.run(Ping.new(0))
    ran.should eq ["plain", "always"]
  end

  it "does not rerun a handler for the event it is handling" do
    editor = Editor.new
    values = [] of Int32
    editor.hooks.on(Ping) do |event|
      values << event.value
      editor.hooks.run(Ping.new(event.value))
      editor.hooks.run(Ping.new(event.value + 1)) if event.value < 2
    end
    editor.hooks.run(Ping.new(0))
    values.should eq [0, 1, 2]
  end

  it "runs every handler and raises the errors after" do
    editor = Editor.new
    ran = [] of Int32
    editor.hooks.on(Ping) { ran << 1; raise "one" }
    editor.hooks.on(Ping) { ran << 2 }
    editor.hooks.on(Ping) { ran << 3; raise "three" }
    error = expect_raises(HookError, "2 hook handlers raised, first: one") do
      editor.hooks.run(Ping.new(0))
    end
    ran.should eq [1, 2, 3]
    error.errors.map(&.message).should eq ["one", "three"]
    error.cause.should be error.errors.first
  end

  it "raises after an option changed when a handler raised" do
    editor = Editor.new
    editor.hooks.on(OptionChanged) { raise "fail" }
    expect_raises(HookError, "hook handler raised: fail") { editor[WIDTH] = 1 }
    editor[WIDTH].should eq 1
  end
end
