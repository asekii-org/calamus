require "../spec_helper"

private def numbers_list : SelectionList
  SelectionList.new(Buffer.new("1\n2\n3\n4\n"), sel(0, 0))
end

private def moved_to(history : SelectionHistory, line : Int) : Nil
  history.selections.set([sel(line, 0)])
  history.record
end

private def cursor_line(list : SelectionList) : Int32
  list.main.cursor.line.to_i
end

describe SelectionHistory do
  it "starts at the initial selections" do
    list = numbers_list
    history = SelectionHistory.new(list)
    history.id.should eq SelectionHistory::FIRST_ID
    history.selections.should be list
    history.nodes.size.should eq 1
    history.buffer.should be list.buffer
  end

  describe "#record" do
    it "adds a state" do
      list = numbers_list
      history = SelectionHistory.new(list)
      list.set([sel(1, 0)])
      history.record.should be_true
      history.id.should eq 1
      history.nodes[1].parent.should eq 0
      history.nodes[0].redo_child.should eq 1
    end

    it "folds equal selections into the current state" do
      history = SelectionHistory.new(numbers_list)
      history.record.should be_false
      history.nodes.size.should eq 1
    end

    it "updates the main index of the current state" do
      list = SelectionList.new(Buffer.new("a b\n"), [sel(0, 0), sel(0, 2)])
      history = SelectionHistory.new(list)
      list.main_index = 0
      history.record.should be_false
      history.nodes[0].selections.main_index.should eq 0
    end

    it "keeps its own copy of each state" do
      list = numbers_list
      history = SelectionHistory.new(list)
      list.set([sel(2, 0)])
      history.nodes[0].selections.main.cursor.should eq Coord.new
    end
  end

  describe "#undo" do
    it "moves the selections back" do
      list = numbers_list
      history = SelectionHistory.new(list)
      moved_to(history, 1)
      moved_to(history, 3)
      history.undo.should be_true
      cursor_line(list).should eq 1
      history.undo.should be_true
      cursor_line(list).should eq 0
      history.undo.should be_false
      cursor_line(list).should eq 0
    end

    it "moves back *count* states" do
      list = numbers_list
      history = SelectionHistory.new(list)
      moved_to(history, 1)
      moved_to(history, 3)
      history.undo(2).should be_true
      cursor_line(list).should eq 0
    end

    it "skips states that edits made equal" do
      list = numbers_list
      history = SelectionHistory.new(list)
      moved_to(history, 3)
      moved_to(history, 0)
      list.set([sel(0, 0, 0, 1)])
      history.record
      list.erase
      history.record
      history.undo.should be_true
      list.contents.should eq ["4"]
      cursor_line(list).should eq 2
    end
  end

  describe "#redo" do
    it "moves the selections forward again" do
      list = numbers_list
      history = SelectionHistory.new(list)
      moved_to(history, 2)
      moved_to(history, 3)
      history.undo(2)
      history.redo.should be_true
      cursor_line(list).should eq 2
      history.redo.should be_true
      history.redo.should be_false
      cursor_line(list).should eq 3
    end

    it "follows the branch of the last undo" do
      list = numbers_list
      history = SelectionHistory.new(list)
      moved_to(history, 1)
      history.undo
      moved_to(history, 2)
      history.nodes.size.should eq 3
      history.nodes[2].parent.should eq 0
      history.undo
      history.redo
      cursor_line(list).should eq 2
    end
  end

  describe "#move_to" do
    it "moves across branches" do
      list = numbers_list
      history = SelectionHistory.new(list)
      moved_to(history, 1)
      moved_to(history, 2)
      history.undo(2)
      moved_to(history, 3)
      history.move_to(2).should be_true
      cursor_line(list).should eq 2
      history.undo(2)
      history.redo(2)
      history.id.should eq 2
    end

    it "returns false for an unknown state" do
      list = numbers_list
      history = SelectionHistory.new(list)
      history.move_to(4).should be_false
      history.move_to(-1).should be_false
      cursor_line(list).should eq 0
    end
  end

  describe SelectionHistory::Node do
    it "returns its selections moved through edits" do
      list = numbers_list
      history = SelectionHistory.new(list)
      moved_to(history, 3)
      list.buffer.erase(Coord.new..Coord.new(0, 1))
      history.nodes[1].selections.main.cursor.should eq Coord.new(2, 0)
    end
  end
end
