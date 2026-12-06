require "./spec_helper"
require "file_utils"

# Returns a view over a buffer named "test" of *text* without its markers,
# selecting the marked spans like `marked_list`.
private def view_of(text : String) : View
  list = marked_list(text)
  editor = Editor.new
  view = editor.open_view(editor.buffers.create("test", text_of(list.buffer)))
  view.selections = SelectionList.new(view.buffer, list.to_a)
  view
end

# Returns the selections of *view* without their captures.
private def selections_of(view : View) : Array(Selection)
  view.selections.map { |selection| Selection.new(selection.anchor, selection.cursor) }
end

describe Actions do
  describe "selection actions" do
    it "moves and extends cursors" do
      view = view_of("abc\ndef\n")
      view.run(Actions::MoveCursor.new(:right, 2))
      selections_of(view).should eq [sel(0, 2)]
      view.run(Actions::MoveCursor.new(:left, extend: true))
      selections_of(view).should eq [sel(0, 2, 0, 1)]
      view.run(Actions::MoveCursor.new(:down))
      selections_of(view).should eq [sel(1, 1)]
    end

    it "selects words" do
      view = view_of("foo bar baz\n")
      view.run(Actions::SelectWord.new(:next_start))
      selections_of(view).should eq [sel(0, 0, 0, 3)]
      view.run(Actions::SelectWord.new(:next_end, count: 2))
      selections_of(view).should eq [sel(0, 7, 0, 10)]
      view.run(Actions::SelectWord.new(:previous_start, extend: true))
      selections_of(view).should eq [sel(0, 7, 0, 8)]
    end

    it "selects to characters" do
      view = view_of("foo bar\n")
      view.run(Actions::SelectToChar.new('b'))
      selections_of(view).should eq [sel(0, 0, 0, 4)]
      view.run(Actions::SelectToChar.new('f', inclusive: false, backward: true))
      selections_of(view).should eq [sel(0, 4, 0, 1)]
    end

    it "repeats the last object selection" do
      view = view_of("a,b,c\n")
      view.run(Actions::SelectToChar.new(',', inclusive: false))
      selections_of(view).should eq [sel(0, 0, 0, 0)]
      view.run(Actions::MoveCursor.new(:right, 2))
      view.run(Actions::RepeatLastSelect.new)
      selections_of(view).should eq [sel(0, 2, 0, 2)]
      view.last_select.should eq Actions::SelectToChar.new(',', inclusive: false)
    end

    it "repeats nothing without a last selection" do
      view = view_of("a\n")
      view.run(Actions::RepeatLastSelect.new)
      selections_of(view).should eq [sel(0, 0)]
    end

    it "selects lines" do
      view = view_of("ab%(c\nd)e\n")
      view.run(Actions::SelectWholeLines.new)
      selections_of(view).should eq [sel(0, 0, 1, 2)]
      view.run(Actions::TrimPartialLines.new)
      selections_of(view).should eq [sel(0, 0, 1, 2)]
      view.run(Actions::SplitLines.new)
      selections_of(view).should eq [sel(0, 0, 0, 3), sel(1, 0, 1, 2)]
    end

    it "selects matching pairs" do
      view = view_of("(a [b])\n")
      view.run(Actions::SelectMatching.new)
      selections_of(view).should eq [sel(0, 0, 0, 6)]
    end

    it "selects the whole buffer" do
      view = view_of("ab\ncd\n")
      view.run(Actions::SelectAll.new)
      selections_of(view).should eq [sel(0, 0, 1, 2)]
    end

    it "selects objects" do
      view = view_of("foo b%(a)r\n")
      view.run(Actions::SelectObject.new(:word, inner: true))
      selections_of(view).should eq [sel(0, 4, 0, 6)]
      view.last_select.should eq Actions::SelectObject.new(:word, inner: true)
    end

    it "selects surrounding pairs" do
      view = view_of("(a%(b)c)\n")
      view.run(Actions::SelectSurrounding.new('(', ')', inner: true))
      selections_of(view).should eq [sel(0, 1, 0, 3)]
      view.run(Actions::SelectSurrounding.new('(', ')'))
      selections_of(view).should eq [sel(0, 0, 0, 4)]
    end

    it "duplicates, collapses and flips" do
      view = view_of("%(ab)\n")
      view.run(Actions::Flip.new)
      selections_of(view).should eq [sel(0, 1, 0, 0)]
      view.run(Actions::EnsureForward.new)
      selections_of(view).should eq [sel(0, 0, 0, 1)]
      view.run(Actions::Collapse.new)
      selections_of(view).should eq [sel(0, 1)]
    end

    it "keeps, removes and rotates selections" do
      view = view_of("%(a) %(b) %(c)\n")
      view.selections.main_index.should eq 2
      view.run(Actions::RotateSelections.new)
      view.selections.main_index.should eq 0
      view.run(Actions::RemoveSelection.new)
      selections_of(view).should eq [sel(0, 2), sel(0, 4)]
      view.run(Actions::KeepSelection.new(1))
      selections_of(view).should eq [sel(0, 4)]
      expect_raises(NoSelectionsError) { view.run(Actions::RemoveSelection.new) }
      expect_raises(IndexError, "invalid selection index: 3") { view.run(Actions::KeepSelection.new(3)) }
    end

    it "copies selections to the next lines" do
      view = view_of("%(a)b\ncd\n")
      view.run(Actions::CopyToNextLines.new)
      selections_of(view).should eq [sel(0, 0), sel(1, 0)]
    end

    it "selects boundaries and trims" do
      view = view_of("%( ab )\n")
      view.run(Actions::Trim.new)
      selections_of(view).should eq [sel(0, 1, 0, 2)]
      view.run(Actions::SelectBoundaries.new)
      selections_of(view).should eq [sel(0, 1), sel(0, 2)]
    end
  end

  describe "edit actions" do
    it "replaces characters and changes case" do
      view = view_of("%(ab)c\n")
      view.run(Actions::ReplaceChars.new('x'))
      text_of(view.buffer).should eq "xxc\n"
      view.run(Actions::SelectAll.new, Actions::ChangeCase.new(:swap))
      text_of(view.buffer).should eq "XXC\n"
    end

    it "yanks, deletes and pastes" do
      view = view_of("%(ab)c\n")
      view.run(Actions::Yank.new('a'))
      view.editor.registers['a'].to_a.should eq ["ab"]
      view.run(Actions::Delete.new)
      text_of(view.buffer).should eq "c\n"
      view.editor.registers['"'].to_a.should eq ["ab"]
      view.run(Actions::Paste.new(register: 'a'))
      text_of(view.buffer).should eq "cab\n"
      view.run(Actions::Paste.new(:insert, count: 2))
      text_of(view.buffer).should eq "cababab\n"
    end

    it "deletes without yanking" do
      view = view_of("%(ab)c\n")
      view.run(Actions::Delete.new(yank: false))
      text_of(view.buffer).should eq "c\n"
      view.editor.registers['"'].to_a.should eq [""]
    end

    it "refuses to paste nothing" do
      expect_raises(ActionError, "nothing to paste") { view_of("a\n").run(Actions::Paste.new(all: true)) }
    end

    it "joins lines" do
      view = view_of("%(a\nb)\n")
      view.run(Actions::JoinLines.new)
      text_of(view.buffer).should eq "a b\n"
    end

    it "indents with the indentwidth option" do
      view = view_of("a\n")
      view[Options::INDENTWIDTH] = 2
      view.run(Actions::Indent.new)
      text_of(view.buffer).should eq "  a\n"
      view.run(Actions::Deindent.new)
      text_of(view.buffer).should eq "a\n"
    end

    it "adds empty lines" do
      view = view_of("a\n")
      view.run(Actions::AddEmptyLines.new(2, above: true))
      text_of(view.buffer).should eq "\n\na\n"
    end

    it "rotates contents" do
      view = view_of("%(a) %(b)\n")
      view.run(Actions::RotateContents.new)
      text_of(view.buffer).should eq "b a\n"
    end
  end

  describe "search actions" do
    it "searches and stores the pattern" do
      view = view_of("foo foo foo\n")
      view.run(Actions::Search.new(Pattern.new("foo")))
      selections_of(view).should eq [sel(0, 4, 0, 6)]
      view.editor.registers['/'].to_a.should eq ["foo"]
      view.run(Actions::SearchNext.new)
      selections_of(view).should eq [sel(0, 8, 0, 10)]
      view.run(Actions::SearchNext.new(backward: true, append: true))
      selections_of(view).should eq [sel(0, 4, 0, 6), sel(0, 8, 0, 10)]
      view.run(Actions::JumpBackward.new)
      selections_of(view).should eq [sel(0, 0)]
    end

    it "searches for the stored pattern" do
      view = view_of("ab ab\n")
      expect_raises(ActionError, "no search pattern") { view.run(Actions::Search.new) }
      view.run(Actions::UseSelectionAsPattern.new(word_boundaries: false))
      view.editor.registers['/'].to_a.should eq ["a"]
      view.run(Actions::Search.new)
      selections_of(view).should eq [sel(0, 3, 0, 3)]
    end

    it "selects, splits and keeps matches" do
      view = view_of("%(ab cd ef)\n")
      view.run(Actions::SplitMatches.new(Pattern.new(" ")))
      selections_of(view).should eq [sel(0, 0, 0, 1), sel(0, 3, 0, 4), sel(0, 6, 0, 7)]
      view.run(Actions::KeepMatching.new(Pattern.new("c"), invert: true))
      selections_of(view).should eq [sel(0, 0, 0, 1), sel(0, 6, 0, 7)]
      view.run(Actions::SelectAll.new, Actions::SelectMatches.new(Pattern.new("(\\w)\\w"), group: 1))
      selections_of(view).should eq [sel(0, 0), sel(0, 3), sel(0, 6)]
    end
  end

  describe "goto actions" do
    it "goes to lines and targets" do
      view = view_of("ab\n  cd\n")
      view.run(Actions::GotoLine.new(1))
      selections_of(view).should eq [sel(1, 0)]
      view.run(Actions::Goto.new(:first_non_blank))
      selections_of(view).should eq [sel(1, 2)]
      view.run(Actions::Goto.new(:line_end))
      selections_of(view).should eq [sel(1, 3)]
      view.run(Actions::Goto.new(:buffer_begin, extend: true))
      selections_of(view).should eq [sel(1, 3, 0, 0)]
      view.run(Actions::Goto.new(:buffer_end))
      selections_of(view).should eq [sel(1, 4)]
    end

    it "goes to the last modification" do
      view = view_of("ab\ncd\n")
      expect_raises(ActionError, "no last modification position") { view.run(Actions::Goto.new(:last_modification)) }
      view.run(Actions::GotoLine.new(1), Actions::ReplaceChars.new('x'), Actions::GotoLine.new(0))
      view.run(Actions::Goto.new(:last_modification))
      selections_of(view).should eq [sel(1, 0)]
    end

    it "goes to the last buffer" do
      view = view_of("a\n")
      expect_raises(ActionError, "no last buffer") { view.run(Actions::GotoLastBuffer.new) }
      first = view.buffer
      view.editor.buffers.create("other")
      view.run(Actions::SwitchBuffer.new("other"))
      view.run(Actions::GotoLastBuffer.new)
      view.buffer.should be first
    end

    it "switches buffers, pushing a jump" do
      view = view_of("a\n%(b)\n")
      other = view.editor.buffers.create("other")
      view.run(Actions::SwitchBuffer.new("test"))
      view.jumps.jumps.should be_empty
      view.run(Actions::SwitchBuffer.new("other"))
      view.buffer.should be other
      view.run(Actions::JumpBackward.new)
      view.buffer.name.should eq "test"
      selections_of(view).should eq [sel(1, 0)]
      expect_raises(BufferError, "no such buffer 'missing'") { view.run(Actions::SwitchBuffer.new("missing")) }
    end

    it "opens the file under the selection" do
      dir = File.tempname("textedit-goto")
      Dir.mkdir(dir)
      path = File.join(dir, "target.txt")
      File.write(path, "hello\n")
      view = view_of("#{path}\n")
      view.run(Actions::SelectToLineEnd.new)
      view.run(Actions::GotoFile.new)
      view.buffer.path.should eq path
      text_of(view.buffer).should eq "hello\n"
      view.run(Actions::JumpBackward.new)
      view.buffer.name.should eq "test"
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "refuses missing and invalid file names" do
      view = view_of("%(no-such-file)\n")
      expect_raises(ActionError, "unable to find file 'no-such-file'") { view.run(Actions::GotoFile.new) }
      view = view_of("%(a'b)\n")
      expect_raises(ActionError, "filename contains invalid characters: 'a'b'") { view.run(Actions::GotoFile.new) }
    end

    it "moves through the jump list" do
      view = view_of("a\nb\nc\n")
      expect_raises(ActionError, "no previous jump") { view.run(Actions::JumpBackward.new) }
      view.run(Actions::GotoLine.new(1), Actions::GotoLine.new(2))
      view.run(Actions::JumpBackward.new(2))
      selections_of(view).should eq [sel(0, 0)]
      view.run(Actions::JumpForward.new)
      selections_of(view).should eq [sel(1, 0)]
      view.run(Actions::JumpForward.new)
      expect_raises(ActionError, "no next jump") { view.run(Actions::JumpForward.new) }
    end
  end

  describe "history actions" do
    it "undoes and redoes, selecting the changes" do
      view = view_of("ab\ncd\n")
      expect_raises(ActionError, "nothing left to undo") { view.run(Actions::Undo.new) }
      view.run(Actions::GotoLine.new(1), Actions::ReplaceChars.new('x'), Actions::GotoLine.new(0))
      view.run(Actions::Undo.new)
      text_of(view.buffer).should eq "ab\ncd\n"
      selections_of(view).should eq [sel(1, 0)]
      view.run(Actions::Undo.new(redo: true))
      text_of(view.buffer).should eq "ab\nxd\n"
      expect_raises(ActionError, "nothing left to redo") { view.run(Actions::Undo.new(redo: true)) }
    end

    it "moves through the history across branches" do
      view = view_of("a\n")
      view.run(Actions::ReplaceChars.new('b'))
      view.run(Actions::Undo.new)
      view.run(Actions::ReplaceChars.new('c'))
      view.run(Actions::MoveInHistory.new)
      text_of(view.buffer).should eq "b\n"
      view.run(Actions::MoveInHistory.new)
      text_of(view.buffer).should eq "a\n"
      view.run(Actions::MoveInHistory.new(2, forward: true))
      text_of(view.buffer).should eq "c\n"
      expect_raises(ActionError, "no such change: #3 (2)") { view.run(Actions::MoveInHistory.new(forward: true)) }
    end

    it "refuses missing selection states" do
      view = view_of("a\n")
      expect_raises(ActionError, "no selection change to undo") { view.run(Actions::UndoSelections.new) }
      expect_raises(ActionError, "no selection change to redo") { view.run(Actions::UndoSelections.new(redo: true)) }
    end
  end

  describe "saved selections" do
    it "saves and restores selections" do
      view = view_of("%(a) %(b)\n")
      view.run(Actions::SaveSelections.new)
      view.editor.registers['^'].to_a.should eq ["test@#{view.buffer.timestamp}@0", "1.3,1.3", "1.1,1.1"]
      view.run(Actions::Collapse.new, Actions::KeepSelection.new(0))
      view.run(Actions::RestoreSelections.new)
      selections_of(view).should eq [sel(0, 0), sel(0, 2)]
      view.selections.main_index.should eq 1
    end

    it "combines with saved selections" do
      view = view_of("%(a) b %(c)\n")
      view.run(Actions::SaveSelections.new('x'))
      view.run(Actions::KeepSelection.new(0), Actions::SelectWord.new(:next_start))
      view.run(Actions::RestoreSelections.new('x', :append))
      selections_of(view).should eq [sel(0, 0), sel(0, 1), sel(0, 4)]
    end

    it "restores selections of another buffer" do
      view = view_of("a\n")
      view.run(Actions::SaveSelections.new)
      first = view.buffer
      view.buffer = view.editor.buffers.create("other")
      view.run(Actions::RestoreSelections.new)
      view.buffer.should be first
    end

    it "refuses other registers and missing selections" do
      view = view_of("a\n")
      expect_raises(ActionError, "selections can only be saved to the '^' and alphabetic registers") do
        view.run(Actions::SaveSelections.new('"'))
      end
      expect_raises(ActionError, "register 'b' does not contain a selections desc") do
        view.run(Actions::RestoreSelections.new('b'))
      end
      view.editor.registers['b'] = ["junk", "1.1,1.1"]
      expect_raises(ActionError, "expected <buffer>@<timestamp>@main_index") do
        view.run(Actions::RestoreSelections.new('b'))
      end
    end
  end
end
