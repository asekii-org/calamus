require "../spec_helper"
require "file_utils"

# Returns a view over a buffer named "test" of *text* without its markers,
# selecting the marked spans like `marked_list`.
private def completion_view(text : String, editor : Editor = Editor.new) : View
  list = marked_list(text)
  view = editor.open_view(editor.buffers.create("test", text_of(list.buffer)))
  view.selections = SelectionList.new(view.buffer, list.to_a, main_index: 0)
  view
end

# Returns the texts of the candidates of *completion*.
private def texts_of(completion : Completion?) : Array(String)?
  completion.try &.candidates.map(&.text)
end

# Returns the events of the completion hooks fired in *view*, as strings.
private def completion_events(view : View) : Array(String)
  events = [] of String
  view.hooks.on(InsertCompletionShow) { events << "show" }
  view.hooks.on(InsertCompletionHide) { |event| events << "hide #{event.ranges.join(' ')}" }
  events
end

# Yields a new directory holding the files *names*, a name ending with `/`
# making a directory, and removes it afterwards.
private def with_files(*names : String, &)
  dir = File.join(Dir.tempdir, "calamus-completion-#{Random.new.hex(8)}")
  Dir.mkdir_p(dir)
  names.each do |name|
    path = File.join(dir, name)
    name.ends_with?('/') ? Dir.mkdir_p(path) : File.write(path, "")
  end
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe Completers::Words do
  it "offers the matching words of the buffer, best first" do
    view = completion_view("foobar foobaz football bar\nf%(o)\n")
    texts_of(Completers::Words.new.complete(view)).should eq ["foobar", "foobaz", "football"]
  end

  it "completes the word before the main cursor" do
    view = completion_view("foobar\nx fo%( )\n")
    completion = Completers::Words.new.complete(view).should_not be_nil
    completion.range.should eq Coord.new(1, 2)...Coord.new(1, 4)
  end

  it "offers nothing after a non-word character" do
    Completers::Words.new.complete(completion_view("foobar\nfo %(x)\n")).should be_nil
  end

  it "leaves out the words being edited" do
    view = completion_view("foobar\nfo%(o)\n")
    texts_of(Completers::Words.new.complete(view)).should eq ["foobar"]
  end

  it "keeps a word being edited that occurs elsewhere too" do
    view = completion_view("foo foobar\nfo%(o)\n")
    texts_of(Completers::Words.new.complete(view)).should eq ["foo", "foobar"]
  end

  it "leaves out the typed word itself" do
    view = completion_view("fo foobar\nfo%(\n)")
    texts_of(Completers::Words.new.complete(view)).should eq ["foobar"]
  end

  it "offers the words of the other buffers with their buffer names" do
    editor = Editor.new
    editor.buffers.create("other", "fortune\n")
    view = completion_view("foobar\nf%(o)\n", editor)
    completion = Completers::Words.new(all_buffers: true).complete(view).should_not be_nil
    completion.candidates.should eq [Completion::Candidate.new("foobar", "test"), Completion::Candidate.new("fortune", "other")]
    texts_of(Completers::Words.new.complete(view)).should eq ["foobar"]
  end

  it "offers the static words" do
    editor = Editor.new
    editor[Options::STATIC_WORDS] = {"forest"}
    view = completion_view("foobar\nf%(o)\n", editor)
    texts_of(Completers::Words.new.complete(view)).not_nil!.sort.should eq ["foobar", "forest"]
  end

  it "uses the extra word characters" do
    editor = Editor.new
    editor[Options::EXTRA_WORD_CHARS] = {'_', '-'}
    view = completion_view("foo-bar\nfoo%(-)\n", editor)
    texts_of(Completers::Words.new.complete(view)).should eq ["foo-bar"]
  end
end

describe Completers::Lines do
  it "offers the other lines starting with the text before the cursor" do
    view = completion_view("  foo bar\nfoo baz\nbar\n  fo%(o)\n")
    completion = Completers::Lines.new.complete(view).should_not be_nil
    texts_of(completion).should eq ["foo bar", "foo baz"]
    completion.range.should eq Coord.new(3, 2)...Coord.new(3, 4)
  end

  it "offers nothing without matching lines" do
    Completers::Lines.new.complete(completion_view("bar\nf%(o)\n")).should be_nil
  end

  it "offers the lines of the other buffers" do
    editor = Editor.new
    editor.buffers.create("other", "foo qux\n")
    view = completion_view("foo bar\nf%(o)\n", editor)
    texts_of(Completers::Lines.new(all_buffers: true).complete(view)).should eq ["foo bar", "foo qux"]
    texts_of(Completers::Lines.new.complete(view)).should eq ["foo bar"]
  end
end

describe Completers::Filenames do
  it "completes an absolute path, with directories ending in a slash" do
    with_files("alpha.txt", "alps/", "beta", ".hidden", "main.o") do |dir|
      view = completion_view("#{dir}/al%(\n)")
      completion = Completers::Filenames.new.complete(view).should_not be_nil
      texts_of(completion).should eq ["#{dir}/alpha.txt", "#{dir}/alps/"]
      completion.range.should eq Coord.new...Coord.new(0, dir.bytesize + 3)
    end
  end

  it "leaves out ignored files unless the typed name is ignored too" do
    with_files("main.cr", "main.o", ".hidden") do |dir|
      texts_of(Completers::Filenames.new.complete(completion_view("#{dir}/m%(a)\n"))).should eq ["#{dir}/main.cr"]
      texts_of(Completers::Filenames.new.complete(completion_view("#{dir}/.h%(i)\n"))).should eq ["#{dir}/.hidden"]
    end
  end

  it "completes a relative name from the directories of the path option" do
    with_files("sub/", "sub/notes.txt") do |dir|
      editor = Editor.new
      editor[Options::PATH] = {dir}
      view = completion_view("sub/no%(t)\n", editor)
      completion = Completers::Filenames.new.complete(view).should_not be_nil
      texts_of(completion).should eq ["sub/notes.txt"]
      completion.range.should eq Coord.new...Coord.new(0, 6)
    end
  end

  it "searches the directory of the buffer's file for %/" do
    with_files("notes.txt", "news.txt") do |dir|
      editor = Editor.new
      editor[Options::PATH] = {"%/"}
      view = editor.open_view(editor.buffers.open(File.join(dir, "file.txt")))
      view.run(Actions::EnterInsert.new, Actions::Type.new("no"))
      texts_of(Completers::Filenames.new(require_slash: false).complete(view)).should eq ["notes.txt"]
    end
  end

  it "needs a slash unless told otherwise" do
    with_files("notes.txt") do |dir|
      editor = Editor.new
      editor[Options::PATH] = {dir}
      view = completion_view("no%(t)\n", editor)
      Completers::Filenames.new.complete(view).should be_nil
      texts_of(Completers::Filenames.new(require_slash: false).complete(view)).should eq ["notes.txt"]
    end
  end

  it "completes paths starting with a tilde" do
    view = completion_view("~%(/)\n")
    completion = Completers::Filenames.new.complete(view)
    completion.try &.candidates.each(&.text.starts_with?("~/").should be_true)
  end

  it "offers nothing for a path starting with two slashes" do
    Completers::Filenames.new.complete(completion_view("//u%(s)\n")).should be_nil
  end
end

describe "insert completion actions" do
  it "finds completions with the completers option" do
    view = completion_view("foobar foobaz\nf%(o)\n")
    events = completion_events(view)
    view.run(Actions::EnterInsert.new(InsertMode::Append), Actions::UpdateCompletion.new)
    texts_of(view.completion).should eq ["foobar", "foobaz"]
    view.selected_candidate.should be_nil
    events.should eq ["show"]
  end

  it "does nothing outside insert mode" do
    view = completion_view("foobar\nf%(o)\n")
    view.run(Actions::UpdateCompletion.new)
    view.completion.should be_nil
  end

  it "cycles through the candidates and back to the typed text" do
    view = completion_view("foobar foobaz\nf%(o)\n")
    view.run(Actions::EnterInsert.new(InsertMode::Append), Actions::SelectCandidate.new)
    view.selected_candidate.should eq 0
    view.buffer[1].should eq "foobar\n"
    view.run(Actions::SelectCandidate.new)
    view.buffer[1].should eq "foobaz\n"
    view.run(Actions::SelectCandidate.new)
    view.selected_candidate.should be_nil
    view.buffer[1].should eq "fo\n"
    view.run(Actions::SelectCandidate.new(-1))
    view.buffer[1].should eq "foobaz\n"
    view.run(Actions::SelectCandidate.new(0, relative: false))
    view.buffer[1].should eq "foobar\n"
    view.completion.not_nil!.range.should eq Coord.new(1)...Coord.new(1, 6)
  end

  it "replaces the same text at every cursor" do
    view = completion_view("foobar\n  f%(o)\nf%(o)\nxy%(z)\n")
    view.run(Actions::EnterInsert.new(InsertMode::Append), Actions::SelectCandidate.new)
    text_of(view.buffer).should eq "foobar\n  foobar\nfoobar\nxyz\n"
  end

  it "keeps the selected candidate when typing on" do
    view = completion_view("foobar\nf%(o)\n")
    events = completion_events(view)
    view.run(Actions::EnterInsert.new(InsertMode::Append), Actions::SelectCandidate.new, Actions::Type.new("!"))
    view.buffer[1].should eq "foobar!\n"
    view.completion.should be_nil
    events.should eq ["show", "hide #{sel(1, 0, 1, 5)}"]
  end

  it "drops the completions when the insertion ends" do
    view = completion_view("foobar\nf%(o)\n")
    events = completion_events(view)
    view.run(Actions::EnterInsert.new(InsertMode::Append), Actions::UpdateCompletion.new, Actions::ExitInsert.new)
    view.completion.should be_nil
    events.should eq ["show", "hide "]
  end

  it "recomputes stale completions" do
    view = completion_view("foobar fizz\nf%(o)\n")
    view.run(Actions::EnterInsert.new(InsertMode::Append), Actions::UpdateCompletion.new)
    texts_of(view.completion).should eq ["foobar"]
    view.run(Actions::EraseBefore.new, Actions::Type.new("i"), Actions::SelectCandidate.new)
    view.buffer[1].should eq "fizz\n"
  end

  it "records the edit of a candidate instead of selecting it" do
    view = completion_view("foobar\nf%(o)\nf%(o)\n")
    view.run(Actions::EnterInsert.new(InsertMode::Append), Actions::UpdateCompletion.new,
      Actions::SelectCandidate.new, Actions::ExitInsert.new)
    view.last_insert.should eq [
      Actions::EnterInsert.new(InsertMode::Append),
      Actions::EraseBefore.new, Actions::EraseBefore.new, Actions::Type.new("foobar"),
    ] of Action
    view.run(Actions::Undo.new)
    view.selections = SelectionList.new(view.buffer, [sel(2, 1)])
    view.run(Actions::RepeatLastInsert.new)
    text_of(view.buffer).should eq "foobar\nfo\nfoobar\n"
  end

  it "records the edit of a candidate in macros" do
    view = completion_view("foobar\nf%(o)\n")
    view.run(Actions::ToggleMacroRecording.new, Actions::EnterInsert.new(InsertMode::Append),
      Actions::SelectCandidate.new, Actions::ExitInsert.new, Actions::ToggleMacroRecording.new)
    view.editor.macros['@'].should eq [
      Actions::EnterInsert.new(InsertMode::Append),
      Actions::EraseBefore.new, Actions::EraseBefore.new, Actions::Type.new("foobar"),
      Actions::ExitInsert.new,
    ] of Action
  end

  it "completes with an explicit completer" do
    view = completion_view("foo bar\nf%(o)\n")
    view.run(Actions::EnterInsert.new(InsertMode::Append), Actions::ExplicitComplete.new(Completers::Lines.new))
    texts_of(view.completion).should eq ["foo bar"]
    view.run(Actions::SelectCandidate.new)
    view.buffer[1].should eq "foo bar\n"
  end

  it "completes explicitly with autocompletion off" do
    editor = Editor.new
    editor[Options::AUTOCOMPLETE] = false
    view = completion_view("foo bar\nf%(o)\n", editor)
    view.run(Actions::EnterInsert.new(InsertMode::Append), Actions::UpdateCompletion.new)
    view.completion.should be_nil
    view.run(Actions::ExplicitComplete.new(Completers::Words.new), Actions::UpdateCompletion.new)
    texts_of(view.completion).should eq ["foo"]
  end

  it "toggles autocompletion for the insertion" do
    view = completion_view("foobar\nf%(o)\n")
    view.run(Actions::EnterInsert.new(InsertMode::Append), Actions::UpdateCompletion.new, Actions::ToggleAutoComplete.new)
    view.completion.should be_nil
    view.run(Actions::UpdateCompletion.new)
    view.completion.should be_nil
    view.run(Actions::ToggleAutoComplete.new, Actions::UpdateCompletion.new)
    texts_of(view.completion).should eq ["foobar"]
  end

  it "does nothing to select without candidates" do
    view = completion_view("bar\nf%(o)\n")
    view.run(Actions::EnterInsert.new(InsertMode::Append), Actions::SelectCandidate.new)
    view.buffer[1].should eq "fo\n"
    view.completion.should be_nil
  end

  it "raises outside insert mode" do
    view = completion_view("foobar\nf%(o)\n")
    expect_raises(ActionError, "not in insert mode") { view.run(Actions::SelectCandidate.new) }
    expect_raises(ActionError, "not in insert mode") { view.run(Actions::ExplicitComplete.new(Completers::Lines.new)) }
    expect_raises(ActionError, "not in insert mode") { view.run(Actions::ToggleAutoComplete.new) }
  end

  it "runs completers written by users" do
    editor = Editor.new
    editor[Options::COMPLETERS] = {SmileCompleter.new}
    view = completion_view("a%(:)\n", editor)
    view.run(Actions::EnterInsert.new(InsertMode::Append), Actions::SelectCandidate.new)
    view.buffer[0].should eq "a🙂\n"
  end
end

private record SmileCompleter < Completer do
  def complete(view : View) : Completion?
    cursor = view.selections.main.cursor
    return unless cursor.column > 0 && view.buffer[cursor.line].byte_at(cursor.column.to_i - 1) == ':'.ord
    Completion.new([Completion::Candidate.new("🙂", "smile")], view.buffer.char_prev(cursor)...cursor)
  end
end
