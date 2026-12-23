module Calamus
  # A tree of the states of one `SelectionList`, so selection changes can
  # be undone and redone apart from text changes.
  #
  # Record the list after each command with `#record`; `#undo`, `#redo` and
  # `#move_to` set the list to an earlier state. Undoing never discards a
  # state: recording after an undo starts a new branch, and `#move_to`
  # reaches any state. Every state follows the buffer's later edits, and
  # states that end up equal to the current one are skipped.
  #
  # ```
  # history = SelectionHistory.new(list)
  # list.reselect { |sel| Selectors.word(list.buffer, sel) }
  # history.record
  # history.undo # => true, and list is back to its first selections
  # ```
  class SelectionHistory
    # A state in a `SelectionHistory`, reached from its parent state.
    class Node
      # Returns the id of the state this one was recorded after, or `nil` for
      # the initial state.
      getter parent : Int32?

      # Returns the id of the state `SelectionHistory#redo` moves to, or `nil`.
      getter redo_child : Int32?

      protected setter redo_child : Int32?
      protected getter stored : SelectionList

      protected def initialize(@parent : Int32?, @stored : SelectionList)
      end

      # Returns a copy of the selections of this state, moved through the
      # buffer's edits since they were recorded.
      def selections : SelectionList
        current.dup
      end

      protected def stored=(selections : SelectionList) : Nil
        @stored = selections.dup
      end

      protected def current : SelectionList
        @stored.update
        @stored
      end
    end

    # The id of the initial state.
    FIRST_ID = 0

    # Returns the list whose states this history keeps.
    getter selections : SelectionList

    # Returns the id of the current state in `#nodes`.
    getter id : Int32 = FIRST_ID

    # Creates the history of *selections*, whose initial state is their
    # current one.
    def initialize(@selections : SelectionList)
      @nodes = [Node.new(nil, selections.dup)]
    end

    def buffer : Buffer
      @selections.buffer
    end

    # Returns the tree of states, indexed by id.
    #
    # The view is read-only and must not be kept across `#record`.
    def nodes : ArrayView(Node)
      ArrayView.new(@nodes)
    end

    # Records the list as a new state after the current one and returns
    # `true`, or returns `false` and only updates the current state when
    # it has the same selections.
    def record : Bool
      selections = @selections
      node = @nodes[@id]
      if node.current.same_selections?(selections)
        node.stored = selections
        return false
      end

      id = @nodes.size
      @nodes << Node.new(@id, selections.dup)
      node.redo_child = id
      @id = id
      true
    end

    # Moves back *count* times to the previous state with other selections
    # and sets the list to it. Returns `false` when there is no such state.
    def undo(count : Int = 1) : Bool
      steps(count) { step(backward: true) }
    end

    # Moves forward *count* times to the next state with other selections,
    # following the path of the last undo, and sets the list to it. Returns
    # `false` when there is no such state.
    def redo(count : Int = 1) : Bool
      steps(count) { step(backward: false) }
    end

    # Moves to the state *id*, across branches, and sets the list to it.
    # Returns `false` when no such state exists.
    #
    # Redo follows the path taken.
    def move_to(id : Int) : Bool
      return false unless 0 <= id < @nodes.size
      _, path = UndoTree.route(@id, id.to_i32) { |node_id| @nodes[node_id].parent }
      path.each { |node_id| @nodes[@nodes[node_id].parent.not_nil!].redo_child = node_id }
      @id = id.to_i32
      @selections.assign(@nodes[@id].current)
      true
    end

    private def steps(count : Int, &) : Bool
      moved = false
      Math.max(count, 1).times do
        break unless yield
        moved = true
      end
      @selections.assign(@nodes[@id].current) if moved
      moved
    end

    # Moves until the selections differ from the current ones, as Kakoune
    # folds states that edits made equal.
    private def step(*, backward : Bool) : Bool
      old = @nodes[@id].current.dup
      loop do
        node = @nodes[@id]
        next_id = backward ? node.parent : node.redo_child
        return false unless next_id
        @nodes[next_id].redo_child = @id if backward
        @id = next_id
        return true unless @nodes[next_id].current.same_selections?(old)
      end
    end
  end
end
