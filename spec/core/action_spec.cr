require "../spec_helper"

private record InsertThenFail < Action, text : String do
  def call(view : View) : Nil
    view.selections.insert(@text)
    raise ActionError.new("failed")
  end
end

private record RunAll < Action, actions : Array(Action) do
  def call(view : View) : Nil
    @actions.each { |action| view.run(action) }
  end
end

private def new_view(text : String) : View
  editor = Editor.new
  editor.open_view(editor.buffers.create("test", text))
end

private def select_in(view : View, *selections : Selection) : Nil
  view.selections = SelectionList.new(view.buffer, selections.to_a)
end

describe View do
  describe "#run" do
    it "performs actions" do
      view = new_view("abc\n")
      view.run(Actions::MoveCursor.new(:right))
      view.selections.to_a.should eq [sel(0, 1)]
      view.run(Actions::MoveCursor.new(:right), Actions::MoveCursor.new(:right))
      view.selections.to_a.should eq [sel(0, 3)]
    end

    it "undoes the edits of one run together" do
      view = new_view("one\ntwo\n")
      select_in(view, sel(0, 0), sel(1, 0))
      view.run(Actions::ReplaceChars.new('x'))
      view.run(Actions::ChangeCase.new(:upper))
      text_of(view.buffer).should eq "Xne\nXwo\n"
      view.run(Actions::Undo.new)
      text_of(view.buffer).should eq "xne\nxwo\n"
      view.run(Actions::Undo.new)
      text_of(view.buffer).should eq "one\ntwo\n"
    end

    it "commits nested runs once" do
      view = new_view("abc\n")
      view.run(RunAll.new([Actions::ReplaceChars.new('x'), Actions::ChangeCase.new(:upper)] of Action))
      text_of(view.buffer).should eq "Xbc\n"
      view.run(Actions::Undo.new)
      text_of(view.buffer).should eq "abc\n"
    end

    it "commits the edits of an action that raises" do
      view = new_view("abc\n")
      expect_raises(ActionError, "failed") { view.run(InsertThenFail.new("x")) }
      view.buffer.current_undo_group.should be_empty
      view.run(Actions::Undo.new)
      text_of(view.buffer).should eq "abc\n"
    end

    it "moves the selections through edits of other views" do
      view = new_view("abc\n")
      other = view.editor.open_view(view.buffer)
      select_in(view, sel(0, 2))
      view.editor.registers['a'] = ["xy"]
      other.run(Actions::Paste.new(:insert, 'a'))
      view.run(Actions::Collapse.new)
      view.selections.to_a.should eq [sel(0, 4)]
    end

    it "records the selections in the history" do
      view = new_view("abc\n")
      view.run(Actions::MoveCursor.new(:right))
      view.run(Actions::MoveCursor.new(:right))
      view.run(Actions::UndoSelections.new)
      view.selections.to_a.should eq [sel(0, 1)]
      view.run(Actions::UndoSelections.new(redo: true))
      view.selections.to_a.should eq [sel(0, 2)]
    end

    it "fires ActionPre and ActionPost" do
      view = new_view("abc\n")
      events = [] of String
      view.hooks.on(ActionPre) { |event| events << "pre #{event.action.class.name.split("::").last}" }
      view.hooks.on(ActionPost) { |event| events << "post #{event.action.class.name.split("::").last}" }
      view.run(Actions::Collapse.new)
      expect_raises(ActionError) { view.run(Actions::JumpForward.new) }
      events.should eq ["pre Collapse", "post Collapse", "pre JumpForward"]
    end

    it "runs the hooks of the buffer and the editor" do
      view = new_view("abc\n")
      count = 0
      view.editor.hooks.on(ActionPost) { count += 1 }
      view.buffer.hooks.on(ActionPost) { count += 1 }
      view.run(Actions::Collapse.new)
      count.should eq 2
    end
  end

  describe "#register" do
    it "computes the dynamic registers" do
      view = new_view("foo bar\n")
      select_in(view, sel(0, 0, 0, 2), sel(0, 4, 0, 6))
      view.register('%').to_a.should eq ["test"]
      view.register('.').to_a.should eq ["foo", "bar"]
      view.register('#').to_a.should eq ["1", "2"]
      view.register('0').to_a.should eq ["", ""]
    end

    it "reads the captures of the selections" do
      view = new_view("ab cd\n")
      view.run(Actions::SelectAll.new, Actions::SelectMatches.new(Pattern.new("(\\w)(\\w)")))
      view.register('0').to_a.should eq ["ab", "cd"]
      view.register('2').to_a.should eq ["b", "d"]
    end

    it "reads the stored registers of the editor" do
      view = new_view("")
      view.editor.registers['a'] = ["x"]
      view.register('a').to_a.should eq ["x"]
      expect_raises(RegisterError) { view.register('!') }
    end
  end

  describe "#set_register" do
    it "sets the stored registers and fires RegisterModified" do
      view = new_view("")
      modified = [] of Char
      view.hooks.on(RegisterModified) { |event| modified << event.register }
      view.set_register('A', ["x", "y"])
      view.editor.registers['a'].to_a.should eq ["x", "y"]
      modified.should eq ['a']
    end

    it "fires RegisterModified in the editor when set through its registers" do
      view = new_view("")
      modified = [] of {View?, Char}
      view.editor.hooks.on(RegisterModified) { |event| modified << {event.view, event.register} }
      view.editor.registers['B'] = ["x"]
      view.set_register('c', ["y"])
      modified.should eq [{nil, 'b'}, {view, 'c'}]
      Registers.new['a'] = ["z"]
      modified.size.should eq 2
    end

    it "sets the captures of the selections" do
      view = new_view("foo bar\n")
      select_in(view, sel(0, 0), sel(0, 4))
      view.set_register('1', ["a", "b"])
      view.register('1').to_a.should eq ["a", "b"]
      view.register('0').to_a.should eq ["", ""]
      view.set_register('1', ["c"])
      view.register('1').to_a.should eq ["c", "c"]
    end

    it "refuses the computed registers" do
      view = new_view("")
      {'%', '.', '#'}.each do |name|
        expect_raises(RegisterError, "register '#{name}' is read-only") { view.set_register(name, ["x"]) }
      end
    end
  end

  describe "macros" do
    it "records and replays actions" do
      view = new_view("a\nb\nc\nd\n")
      view.run(Actions::ToggleMacroRecording.new)
      view.recording.should eq '@'
      view.run(Actions::ChangeCase.new(:upper), Actions::MoveCursor.new(:down))
      view.run(Actions::ToggleMacroRecording.new)
      view.recording.should be_nil
      view.editor.macros['@'].should eq [Actions::ChangeCase.new(:upper), Actions::MoveCursor.new(:down)] of Action
      view.run(Actions::ReplayMacro.new(count: 2))
      text_of(view.buffer).should eq "A\nB\nC\nd\n"
    end

    it "undoes a replay at once" do
      view = new_view("a\nb\nc\n")
      view.editor.macros['q'] = [Actions::ChangeCase.new(:upper), Actions::MoveCursor.new(:down)] of Action
      view.run(Actions::ReplayMacro.new('Q', 3))
      text_of(view.buffer).should eq "A\nB\nC\n"
      view.run(Actions::Undo.new)
      text_of(view.buffer).should eq "a\nb\nc\n"
    end

    it "skips actions that raise" do
      view = new_view("a\n")
      view.run(Actions::ToggleMacroRecording.new('x'))
      expect_raises(ActionError) { view.run(Actions::JumpForward.new) }
      view.run(Actions::Collapse.new)
      view.run(Actions::ToggleMacroRecording.new)
      view.editor.macros['x'].should eq [Actions::Collapse.new] of Action
    end

    it "refuses other registers" do
      view = new_view("")
      expect_raises(ActionError, "macros can only use the '@' and alphabetic registers") do
        view.run(Actions::ToggleMacroRecording.new('"'))
      end
    end

    it "refuses empty and recursive macros" do
      view = new_view("")
      expect_raises(ActionError, "register 'a' is empty") { view.run(Actions::ReplayMacro.new('a')) }
      view.editor.macros['a'] = [Actions::ReplayMacro.new('a')] of Action
      expect_raises(ActionError, "recursive macros call detected") { view.run(Actions::ReplayMacro.new('a')) }
    end
  end
end
