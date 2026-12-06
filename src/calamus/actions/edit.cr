module Calamus::Actions
  # The case changes `ChangeCase` makes.
  enum Case
    # To lowercase: Kakoune `` ` ``.
    Lower
    # To uppercase: Kakoune `~`.
    Upper
    # Each character to the other case: Kakoune `` alt-` ``.
    Swap
  end

  # Replaces every character of each selection with *char*. Kakoune `r`.
  record ReplaceChars < Action, char : Char do
    def call(view : View) : Nil
      view.selections.replace_chars(@char)
    end
  end

  # Changes the case of the text of each selection to *to*.
  record ChangeCase < Action, to : Case do
    def call(view : View) : Nil
      list = view.selections
      case @to
      in .lower? then list.downcase
      in .upper? then list.upcase
      in .swap?  then list.swap_case
      end
    end
  end

  # Stores the text of each selection in *register*. Kakoune `y`.
  record Yank < Action, register : Char = '"' do
    def call(view : View) : Nil
      view.set_register(@register, view.selections.contents)
    end
  end

  # Erases the text of each selection, storing it in *register* first
  # unless *yank* is false. Kakoune `d`, and `alt-d` without yanking.
  record Delete < Action, register : Char = '"', yank : Bool = true do
    def call(view : View) : Nil
      view.set_register(@register, view.selections.contents) if @yank
      view.selections.erase
    end
  end

  # Pastes the values of *register* at each selection by *mode*, *count*
  # times; with *all*, every value at every selection, each then selected.
  # Kakoune `p` `P` `R`, and `alt-p` `alt-P` `alt-R` for all.
  #
  # Raises `ActionError` when *all* is set and the register holds only
  # empty values.
  record Paste < Action, mode : PasteMode = PasteMode::Append, register : Char = '"',
    count : Int32 = 1, all : Bool = false do
    def call(view : View) : Nil
      values = view.register(@register)
      list = view.selections
      if @all
        raise ActionError.new("nothing to paste") if values.all?(&.empty?)
        times(@count).times { list.paste_all(values, @mode) }
      else
        times(@count).times { list.paste(values, @mode) }
      end
    end
  end

  # Joins the lines of each selection, or the line after it, with single
  # spaces, selecting the spaces when *select_spaces* is true. Kakoune
  # `alt-j`, and `alt-J` to select the spaces.
  record JoinLines < Action, select_spaces : Bool = false do
    def call(view : View) : Nil
      view.selections.join_lines(select_spaces: @select_spaces)
    end
  end

  # Indents the lines of each selection *count* levels of the
  # `Options::INDENTWIDTH`, also empty lines when *empty_lines* is true.
  # Kakoune `>`, and `alt->` for empty lines.
  record Indent < Action, count : Int32 = 1, empty_lines : Bool = false do
    def call(view : View) : Nil
      view.selections.indent(times(@count), width: view[Options::INDENTWIDTH], empty_lines: @empty_lines)
    end
  end

  # Removes *count* levels of indentation from the lines of each selection,
  # leaving a line indented by less than that unless *partial* is true.
  # Kakoune `<`, and `alt-<` to leave partial indentation.
  record Deindent < Action, count : Int32 = 1, partial : Bool = true do
    def call(view : View) : Nil
      tabstop = view[Options::TABSTOP]
      width = view[Options::INDENTWIDTH]
      width = tabstop if width.zero?
      view.selections.deindent(times(@count), width: width, tabstop: tabstop, partial: @partial)
    end
  end

  # Aligns the cursors of the selections on the same column, padding by
  # `Options::ALIGNTAB`. Kakoune `&`.
  #
  # Raises `ArgumentError` when a selection spans several lines.
  record Align < Action do
    def call(view : View) : Nil
      view.selections.align(tabstop: view[Options::TABSTOP], tabs: view[Options::ALIGNTAB])
    end
  end

  # Gives the lines of each selection the indentation of the line of the
  # selection at *index*, or of the main one. Kakoune `alt-&`.
  #
  # Raises `IndexError` when *index* is out of range.
  record CopyIndent < Action, index : Int32? = nil do
    def call(view : View) : Nil
      list = view.selections
      list.copy_indent(@index || list.main_index)
    end
  end

  # Expands the tabs in each selection to spaces, at stops every *tabstop*
  # columns, or `Options::TABSTOP`. Kakoune `@`.
  record TabsToSpaces < Action, tabstop : Int32? = nil do
    def call(view : View) : Nil
      view.selections.tabs_to_spaces(tabstop: @tabstop || view[Options::TABSTOP])
    end
  end

  # Replaces the runs of spaces in each selection that reach a tab stop
  # with tabs, at stops every *tabstop* columns, or `Options::TABSTOP`.
  # Kakoune `alt-@`.
  record SpacesToTabs < Action, tabstop : Int32? = nil do
    def call(view : View) : Nil
      view.selections.spaces_to_tabs(tabstop: @tabstop || view[Options::TABSTOP])
    end
  end

  # Inserts *count* empty lines below each selection, or above it when
  # *above* is true. Kakoune `alt-o`, and `alt-O` above.
  record AddEmptyLines < Action, count : Int32 = 1, above : Bool = false do
    def call(view : View) : Nil
      view.selections.add_empty_lines(times(@count), above: @above)
    end
  end

  # Moves the text of each selection to the next selection, in groups of
  # *group* selections or all of them when `0`, or to the previous one
  # when *backward* is true. Kakoune `alt-)`, and `alt-(` backward.
  record RotateContents < Action, group : Int32 = 0, backward : Bool = false do
    def call(view : View) : Nil
      view.selections.rotate_contents(@group, backward: @backward)
    end
  end
end
