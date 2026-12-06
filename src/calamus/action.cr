module Calamus
  # Raised when an action cannot run, with Kakoune's message for the
  # command.
  class ActionError < Exception
  end

  # An operation on a `View`: a selection change, an edit, a jump or a
  # macro step. `Actions` holds those of Kakoune's normal and insert modes.
  #
  # Run actions with `View#run`, which groups their edits for undo and
  # records their selections, macros and hooks. Subclasses implement
  # `#call`; actions are values, compared by their fields.
  #
  # ```
  # record Shout < Calamus::Action do
  #   def call(view : Calamus::View) : Nil
  #     view.selections.upcase
  #   end
  # end
  #
  # view.run(Shout.new)
  # ```
  abstract struct Action
    # Performs the action on *view*.
    #
    # Actions run other actions with `View#run`, not with `#call`.
    abstract def call(view : View) : Nil

    # Returns `true` when the action belongs to insert mode.
    #
    # `View#run` ends an insertion with `Actions::ExitInsert` before
    # running any other action, the way Kakoune leaves insert mode before
    # a normal-mode command. Override it in actions meant to run during an
    # insertion.
    def insert_mode? : Bool
      false
    end

    # Counts below 1 count as 1.
    private def times(count : Int) : Int32
      Math.max(count, 1).to_i32
    end

    private def select_mode(extending : Bool) : SelectMode
      extending ? SelectMode::Extend : SelectMode::Replace
    end

    # Returns *pattern* after storing it in *register*, or the pattern in
    # *register* when *pattern* is `nil`.
    private def pattern_for(view : View, pattern : Pattern?, register : Char) : Pattern
      if pattern
        view.set_register(register, {pattern.source}) unless pattern.source.empty?
        return pattern
      end
      source = view.main_value(register)
      raise ActionError.new("no search pattern") if source.empty?
      Pattern.new(source)
    end

    # Selects *coord* alone, or moves every cursor to it when *extending*.
    private def select_coord(view : View, coord : Coord, extending : Bool) : Nil
      coord = view.buffer.clamp(coord)
      if extending
        view.selections.map! do |sel|
          sel.cursor = coord
          sel
        end
      else
        view.selections = SelectionList.new(view.buffer, Selection.new(coord))
      end
    end
  end

  # Fired in a view before `View#run` performs an action.
  record ActionPre, view : View, action : Action

  # Fired in a view after `View#run` performed an action that did not
  # raise.
  record ActionPost, view : View, action : Action

  # Fired after *register* was set: in the view with `View#set_register`,
  # or in the editor with *view* `nil` when set through `Editor#registers`.
  record RegisterModified, view : View?, register : Char

  # The actions of Kakoune's normal and insert modes, each named after
  # what it does; the doc of each gives the Kakoune keys it stands for.
  #
  # Counts below `1` count as `1`. Selection indices count from `0`, and
  # `nil` means the main selection.
  module Actions
  end
end
