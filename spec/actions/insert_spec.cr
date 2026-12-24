require "../spec_helper"

# Returns a view over a buffer named "test" of *text* without its markers,
# selecting the marked spans like `marked_list`.
private def insert_view(text : String) : View
  list = marked_list(text)
  editor = Editor.new
  view = editor.open_view(editor.buffers.create("test", text_of(list.buffer)))
  view.selections = SelectionList.new(view.buffer, list.to_a)
  view
end

# Returns the selections of *view* without their captures.
private def cursors_of(view : View) : Array(Selection)
  view.selections.map { |selection| Selection.new(selection.anchor, selection.cursor) }
end

# Returns the events of the insert hooks fired in *view*, as strings.
private def insert_events(view : View) : Array(String)
  events = [] of String
  view.hooks.on(InsertBegin) { |event| events << "begin #{event.mode}" }
  view.hooks.on(InsertEnd) { |event| events << "end #{event.mode}" }
  view.hooks.on(InsertChar) { |event| events << "char #{event.char}" }
  view.hooks.on(InsertDelete) { |event| events << "delete #{event.char}" }
  view.hooks.on(InsertMove) { |event| events << "move #{event.motion}" }
  events
end

describe "insert actions" do
  it "types between entering and leaving insert mode" do
    view = insert_view("%(a)b\n")
    view.insert_mode.should be_nil
    view.run(Actions::EnterInsert.new)
    view.insert_mode.should eq InsertMode::Insert
    view.run(Actions::Type.new("xy"))
    view.run(Actions::ExitInsert.new)
    view.insert_mode.should be_nil
    text_of(view.buffer).should eq "xyab\n"
  end

  it "undoes an insertion as one change" do
    view = insert_view("ab\n")
    view.run(Actions::EnterInsert.new, Actions::Type.new("x"), Actions::Type.new("y"))
    view.buffer.current_undo_group.should_not be_empty
    view.run(Actions::ExitInsert.new)
    view.run(Actions::Undo.new)
    text_of(view.buffer).should eq "ab\n"
    expect_raises(ActionError, "nothing left to undo") { view.run(Actions::Undo.new) }
  end

  it "records the selections once per insertion" do
    view = insert_view("ab\n")
    view.run(Actions::EnterInsert.new(:append), Actions::Type.new("x"), Actions::Type.new("y"), Actions::ExitInsert.new)
    view.run(Actions::UndoSelections.new)
    cursors_of(view).should eq [sel(0, 0)]
  end

  it "commits the undo group on request" do
    view = insert_view("ab\n")
    view.run(Actions::EnterInsert.new, Actions::Type.new("x"), Actions::CommitUndoGroup.new)
    view.run(Actions::Type.new("y"), Actions::ExitInsert.new)
    view.run(Actions::Undo.new)
    text_of(view.buffer).should eq "xab\n"
  end

  it "moves the cursors back after appending" do
    view = insert_view("%(ab)c\n")
    view.run(Actions::EnterInsert.new(:append), Actions::Type.new("x"), Actions::ExitInsert.new)
    text_of(view.buffer).should eq "abxc\n"
    cursors_of(view).should eq [sel(0, 0, 0, 2)]
  end

  it "opens lines and fires a new line" do
    view = insert_view("a\n")
    events = insert_events(view)
    view.run(Actions::EnterInsert.new(:open_line_below, 2), Actions::Type.new("k"), Actions::ExitInsert.new)
    text_of(view.buffer).should eq "a\nk\nk\n"
    cursors_of(view).should eq [sel(1, 1), sel(2, 1)]
    events.should eq ["begin OpenLineBelow", "char \n", "char k", "end OpenLineBelow"]
  end

  it "refuses to enter insert mode twice" do
    view = insert_view("a\n")
    view.run(Actions::EnterInsert.new)
    expect_raises(ActionError, "already in insert mode") { view.run(InInsert.new(Actions::EnterInsert.new)) }
    view.insert_mode.should eq InsertMode::Insert
  end

  it "ends the insertion before an action of another mode" do
    view = insert_view("%(a)\n")
    events = insert_events(view)
    actions = [] of Action
    view.hooks.on(ActionPre) { |event| actions << event.action }
    view.run(Actions::EnterInsert.new, Actions::Type.new("x"), Actions::MoveCursor.new(:right))
    view.insert_mode.should be_nil
    actions.should eq [Actions::EnterInsert.new, Actions::Type.new("x"), Actions::ExitInsert.new, Actions::MoveCursor.new(:right)] of Action
    events.should eq ["begin Insert", "char x", "end Insert"]
    view.run(Actions::Undo.new)
    text_of(view.buffer).should eq "a\n"
  end

  it "keeps the insertion for actions belonging to insert mode" do
    view = insert_view("%(a)\n")
    view.run(Actions::EnterInsert.new, InInsert.new(Actions::Type.new("x")))
    view.insert_mode.should eq InsertMode::Insert
    text_of(view.buffer).should eq "xa\n"
  end

  it "records the end of an insertion ended by another action" do
    view = insert_view("%(a)\n")
    view.run(Actions::ToggleMacroRecording.new, Actions::EnterInsert.new, Actions::Type.new("x"),
      Actions::MoveCursor.new(:right), Actions::ToggleMacroRecording.new)
    view.editor.macros['@'].should eq [
      Actions::EnterInsert.new, Actions::Type.new("x"), Actions::ExitInsert.new, Actions::MoveCursor.new(:right),
    ] of Action
  end

  it "refuses insert-mode edits outside insert mode" do
    view = insert_view("a\n")
    expect_raises(ActionError, "not in insert mode") { view.run(Actions::Type.new("x")) }
    expect_raises(ActionError, "not in insert mode") { view.run(Actions::EraseBefore.new) }
    expect_raises(ActionError, "not in insert mode") { view.run(Actions::MoveInsertCursor.new(:left)) }
    view.run(Actions::ExitInsert.new)
    text_of(view.buffer).should eq "a\n"
  end

  it "refuses read-only buffers" do
    view = insert_view("a\n")
    view.buffer.read_only = true
    expect_raises(ReadOnlyError) { view.run(Actions::EnterInsert.new) }
    view.insert_mode.should be_nil
  end

  it "fires a char after each typed character" do
    view = insert_view("a\n")
    events = insert_events(view)
    view.run(Actions::EnterInsert.new, Actions::Type.new("hé"))
    events.should eq ["begin Insert", "char h", "char é"]
  end

  it "erases before and after the cursors" do
    view = insert_view("abc\n%(d)ef\n")
    events = insert_events(view)
    view.run(Actions::EnterInsert.new(:append))
    view.run(Actions::EraseBefore.new)
    text_of(view.buffer).should eq "abc\nef\n"
    view.run(Actions::EraseAfter.new)
    text_of(view.buffer).should eq "abc\nf\n"
    view.run(Actions::EraseBefore.new)
    text_of(view.buffer).should eq "abcf\n"
    events.should eq ["begin Append", "delete d", "delete \n"]
  end

  it "erases nothing at the buffer start" do
    view = insert_view("a\n")
    events = insert_events(view)
    view.run(Actions::EnterInsert.new, Actions::EraseBefore.new)
    text_of(view.buffer).should eq "a\n"
    events.should eq ["begin Insert"]
  end

  it "moves the cursors in insert mode" do
    view = insert_view("ab%(c)d\nefgh\n")
    events = insert_events(view)
    view.run(Actions::EnterInsert.new)
    view.run(Actions::MoveInsertCursor.new(:left))
    cursors_of(view).should eq [sel(0, 1)]
    view.run(Actions::MoveInsertCursor.new(:right, 2))
    cursors_of(view).should eq [sel(0, 3)]
    view.run(Actions::MoveInsertCursor.new(:down))
    cursors_of(view).should eq [sel(1, 3)]
    view.run(Actions::MoveInsertCursor.new(:line_begin))
    cursors_of(view).should eq [sel(1, 0)]
    view.run(Actions::MoveInsertCursor.new(:line_end))
    cursors_of(view).should eq [sel(1, 4)]
    view.run(Actions::MoveInsertCursor.new(:up))
    cursors_of(view).should eq [sel(0, 4)]
    events.should eq ["begin Insert", "move Left", "move Right", "move Down", "move LineBegin", "move LineEnd", "move Up"]
  end

  it "moves the cursors onto line ends in insert mode" do
    view = insert_view("%(a)bcdef\nab\n\nabcdef\n")
    view.run(Actions::EnterInsert.new(:append_at_line_end))
    cursors_of(view).should eq [sel(0, 6)]
    [{1, 2}, {2, 0}, {3, 6}, {3, 6}].each do |(line, column)|
      view.run(Actions::MoveInsertCursor.new(:down))
      cursors_of(view).should eq [sel(line, column)]
    end
    view.run(Actions::MoveInsertCursor.new(:up, 2))
    cursors_of(view).should eq [sel(1, 2)]
  end

  it "inserts register values per selection" do
    view = insert_view("%(a) %(b)\n")
    view.editor.registers['r'] = ["1", "2"]
    view.run(Actions::EnterInsert.new, Actions::InsertRegister.new('r'), Actions::ExitInsert.new)
    text_of(view.buffer).should eq "1a 2b\n"
  end

  it "changes the selections" do
    view = insert_view("%(ab)c\n")
    view.run(Actions::Change.new, Actions::Type.new("x"), Actions::ExitInsert.new)
    text_of(view.buffer).should eq "xc\n"
    view.editor.registers['"'].to_a.should eq ["ab"]
    view.run(Actions::Undo.new)
    text_of(view.buffer).should eq "abc\n"
  end

  it "changes without yanking" do
    view = insert_view("%(ab)c\n")
    view.run(Actions::Change.new(yank: false), Actions::ExitInsert.new)
    text_of(view.buffer).should eq "c\n"
    view.editor.registers['"'].to_a.should eq [""]
  end

  it "keeps the last insertion" do
    view = insert_view("a\n")
    view.last_insert.should be_empty
    view.run(Actions::Change.new, Actions::Type.new("x"), Actions::EraseBefore.new, Actions::Type.new("y"), Actions::ExitInsert.new)
    view.last_insert.should eq [
      Actions::EnterInsert.new(:replace),
      Actions::Type.new("x"),
      Actions::EraseBefore.new,
      Actions::Type.new("y"),
    ] of Action
  end

  it "repeats the last insertion" do
    view = insert_view("ab\n%(c)d\n")
    view.run(Actions::RepeatLastInsert.new)
    text_of(view.buffer).should eq "ab\ncd\n"
    view.run(Actions::KeepSelection.new(0), Actions::Change.new('a'), Actions::Type.new("x"), Actions::ExitInsert.new)
    view.run(Actions::GotoLine.new(0), Actions::Yank.new('a'))
    view.run(Actions::RepeatLastInsert.new)
    text_of(view.buffer).should eq "xb\nxd\n"
    view.insert_mode.should be_nil
    view.editor.registers['a'].to_a.should eq ["a"]
    view.run(Actions::Undo.new)
    text_of(view.buffer).should eq "ab\nxd\n"
  end

  it "refuses to repeat during an insertion" do
    view = insert_view("a\n")
    view.run(Actions::EnterInsert.new, Actions::ExitInsert.new)
    view.run(Actions::EnterInsert.new)
    expect_raises(ActionError, "repeating last insert not available in this context") do
      view.run(InInsert.new(Actions::RepeatLastInsert.new))
    end
  end

  it "records insertions in macros" do
    view = insert_view("a\nb\n")
    view.run(Actions::ToggleMacroRecording.new)
    view.run(Actions::EnterInsert.new, Actions::Type.new("x"), Actions::ExitInsert.new)
    view.run(Actions::ToggleMacroRecording.new)
    view.run(Actions::MoveCursor.new(:down), Actions::ReplayMacro.new)
    text_of(view.buffer).should eq "xa\nxb\n"
    view.run(Actions::Undo.new)
    text_of(view.buffer).should eq "xa\nb\n"
  end

  it "ends the insertion when showing another buffer" do
    view = insert_view("a\n")
    events = insert_events(view)
    first = view.buffer
    view.run(Actions::EnterInsert.new, Actions::Type.new("x"))
    view.buffer = view.editor.buffers.create("other")
    view.insert_mode.should be_nil
    first.current_undo_group.should be_empty
    events.last.should eq "end Insert"
  end
end

# Runs *actions* as an action belonging to insert mode.
private record InInsert < Action, actions : Array(Action) do
  def self.new(action : Action)
    new([action] of Action)
  end

  def call(view : View) : Nil
    @actions.each { |action| view.run(action) }
  end

  def insert_mode? : Bool
    true
  end
end
