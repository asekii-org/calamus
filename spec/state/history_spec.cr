require "../spec_helper"

describe "Buffer history" do
  it "passes Kakoune's test_undo" do
    buffer = kakoune_buffer
    pos = buffer.end_coord
    buffer.insert(pos, "kanaky\n") # change 1
    buffer.commit_undo_group
    buffer.erase(pos...buffer.end_coord) # change 2
    buffer.commit_undo_group
    buffer.insert(Coord.new(2), "tchou\n") # change 3
    buffer.commit_undo_group
    buffer.undo
    buffer.insert(Coord.new(2), "mutch\n") # change 4
    buffer.commit_undo_group
    buffer.erase(Coord.new(2, 1)...Coord.new(2, 5)) # change 5
    buffer.commit_undo_group
    buffer.undo(2)
    buffer.redo(2)
    buffer.undo
    buffer.replace(Coord.new(2)...buffer.end_coord, "foo") # change 6
    buffer.commit_undo_group

    lines_of(buffer).should eq ["allo ?\n", "mais que fais la police\n", "foo\n"]

    buffer.move_to(3)
    lines_of(buffer).should eq ["allo ?\n", "mais que fais la police\n", "tchou\n", " hein ?\n", " youpi\n"]

    buffer.move_to(4)
    lines_of(buffer).should eq ["allo ?\n", "mais que fais la police\n", "mutch\n", " hein ?\n", " youpi\n"]

    buffer.move_to(Buffer::FIRST_HISTORY_ID)
    lines_of(buffer).should eq KAKOUNE_LINES
    buffer.undo.should be_false

    buffer.move_to(5)
    buffer.redo.should be_false

    buffer.move_to(6)
    buffer.redo.should be_false
  end

  it "builds a tree of states" do
    buffer = Buffer.new("a\n")
    buffer.insert(Coord.new, "x")
    buffer.commit_undo_group
    buffer.undo
    buffer.insert(Coord.new, "y")
    buffer.commit_undo_group
    buffer.next_history_id.should eq 3
    buffer.history_id.should eq 2
    buffer.history[1].parent.should eq Buffer::FIRST_HISTORY_ID
    buffer.history[2].parent.should eq Buffer::FIRST_HISTORY_ID
    buffer.history[0].redo_child.should eq 2
    buffer.history[2].undo_group.map(&.content).to_a.should eq ["y"]
  end

  it "commits pending modifications before undoing" do
    buffer = Buffer.new("a\n")
    buffer.insert(Coord.new, "x")
    buffer.current_undo_group.size.should eq 1
    buffer.undo.should be_true
    buffer.to_s.should eq "a\n"
    buffer.redo.should be_true
    buffer.to_s.should eq "xa\n"
  end

  it "refuses to redo over pending modifications" do
    buffer = Buffer.new("a\n")
    buffer.insert(Coord.new, "x")
    buffer.undo
    buffer.insert(Coord.new, "y")
    buffer.redo.should be_false
  end

  it "rejects unknown states" do
    buffer = Buffer.new("a\n")
    buffer.move_to(1).should be_false
    buffer.move_to(-1).should be_false
  end

  it "skips recording when undo is disabled" do
    buffer = Buffer.new("a\n", undo_enabled: false)
    buffer.insert(Coord.new, "x")
    buffer.commit_undo_group
    buffer.next_history_id.should eq 1
    buffer.undo.should be_false
  end

  it "restarts the history at an edit made while undo is disabled" do
    buffer = Buffer.new("a\n")
    buffer.insert(Coord.new, "x")
    buffer.commit_undo_group
    buffer.undo_enabled = false
    buffer.insert(Coord.new, "y")
    buffer.undo_enabled = true
    buffer.undo.should be_false
    buffer.to_s.should eq "yxa\n"
    buffer.history.size.should eq 1
    buffer.modified?.should be_true
  end

  it "tracks the saved state" do
    buffer = Buffer.new("a\n")
    buffer.modified?.should be_false
    buffer.insert(Coord.new, "x")
    buffer.modified?.should be_true
    buffer.notify_saved
    buffer.modified?.should be_false
    buffer.undo
    buffer.modified?.should be_true
    buffer.redo
    buffer.modified?.should be_false
  end

  it "reports the last modification" do
    buffer = Buffer.new("abc\n")
    buffer.last_modification_coord.should be_nil
    buffer.insert(Coord.new(0, 1), "x")
    buffer.insert(Coord.new(0, 3), "y")
    buffer.commit_undo_group
    buffer.last_modification_coord.should eq Coord.new(0, 3)
  end

  describe "#reload" do
    it "applies a line diff that undoes in one step" do
      buffer = Buffer.new("a\nb\nc\nd\n")
      buffer.reload("a\nx\nc\ne\nf\n")
      buffer.to_s.should eq "a\nx\nc\ne\nf\n"
      buffer.modified?.should be_false
      buffer.next_history_id.should eq 2
      buffer.undo.should be_true
      buffer.to_s.should eq "a\nb\nc\nd\n"
      buffer.modified?.should be_true
    end

    it "reloads into an empty buffer and back" do
      buffer = Buffer.new("a\nb\n")
      buffer.reload("")
      lines_of(buffer).should eq ["\n"]
      buffer.undo
      buffer.to_s.should eq "a\nb\n"
    end

    it "logs line changes" do
      buffer = Buffer.new("a\nb\nc\n")
      timestamp = buffer.timestamp
      buffer.reload(["a\n", "c\n", "d\n"])
      changes = buffer.changes_since(timestamp)
      changes.map { |change| {change.type, change.begin.line.to_i, change.end.line.to_i} }.to_a.should eq [
        {Change::Type::Erase, 1, 2},
        {Change::Type::Insert, 2, 3},
      ]
    end

    it "clears the history when undo is disabled" do
      buffer = Buffer.new("a\n", undo_enabled: false)
      buffer.reload("b\n", eol_format: EolFormat::Crlf)
      buffer.to_s.should eq "b\n"
      buffer.next_history_id.should eq 1
      buffer.eol_format.should eq EolFormat::Crlf
    end

    it "keeps every state reachable" do
      buffer = Buffer.new("1\n2\n3\n")
      buffer.insert(Coord.new(1), "x\n")
      buffer.commit_undo_group
      buffer.reload("3\n2\n1\nx\n")
      buffer.move_to(1)
      buffer.to_s.should eq "1\nx\n2\n3\n"
      buffer.move_to(Buffer::FIRST_HISTORY_ID)
      buffer.to_s.should eq "1\n2\n3\n"
      buffer.move_to(2)
      buffer.to_s.should eq "3\n2\n1\nx\n"
    end
  end
end
