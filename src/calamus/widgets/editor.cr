require "texteditutil"
require "texteditutil/syntax"
require "texteditutil/layout"
require "texteditutil/keys"
require "../tui"
require "../style"
require "../paint"
require "../word_bounds"
require "../render"
require "./clipboard"
require "./cursor"
require "./prompt_input"
require "./editor/*"

module Calamus::Widgets
  # A modal text editor with multiple selections, undo, registers, macros,
  # search, completion and syntax colors.
  #
  # ```
  # editor = Calamus::Widgets::Editor.open("shard.yml")
  # editor.width = 80
  # editor.height = 24
  # editor.focus
  # ```
  #
  # Keys come from a `Keymap`. Saving and quitting are up to the program that
  # shows the editor.
  class Editor
    # Rows one step of the mouse wheel scrolls.
    WHEEL_ROWS = 3

    # Columns one step of the mouse wheel scrolls sideways.
    WHEEL_COLUMNS = 6

    # Most candidates the completion list shows at once.
    MAX_CANDIDATES = 8

    # Most columns the completion list takes.
    MAX_CANDIDATE_WIDTH = 40

    # Columns of the fold markers beside the line numbers, a blank included.
    FOLD_WIDTH = 2

    # The look of an editor.
    record Styles,
      base : Style = Style.new,
      line_number : Style = Style.new.foreground("7"),
      cursor_line_number : Style = Style.new.foreground("240"),
      fold : Style = Style.new.foreground("240"),
      end_of_buffer : Style = Style.new.foreground("0"),
      added : Style = Style.new.foreground("2"),
      changed : Style = Style.new.foreground("3"),
      deleted : Style = Style.new.foreground("1"),
      main_selection : Style = Style.new.foreground("15").background("4"),
      selection : Style = Style.new.foreground("0").background("4"),
      selection_cursor : Style = Style.new.foreground("0").background("7"),
      candidate : Style = Style.new.foreground("15").background("237"),
      selected_candidate : Style = Style.new.foreground("0").background("7"),
      status : Style = Style.new.foreground("240"),
      mode : Style = Style.new.reverse(true),
      message : Style = Style.new.foreground("3")

    # What covers a cell, from least to most visible.
    private enum Overlay : UInt8
      None
      Selection
      MainSelection
      SelectionCursor
      Cursor
    end

    private enum Mark
      Added
      Changed
      Deleted
    end

    private record Prompt, ask : TextEditUtil::Keys::Ask, count : Int32, input : PromptInput

    private record Pending,
      effect : TextEditUtil::Keys::CharAct | TextEditUtil::Keys::Ask | Command, count : Int32

    # The colors of the lines on screen, one style prefix per cell.
    private record Colors, key : {Int32, Array(Range(Int32, Int32)), UInt64}, lines : Hash(Int32, Array(String))

    private record Marks, key : {Int32, Int32}, lines : Hash(Int32, Mark)

    # The view being edited, with its buffer, selections and history.
    getter session : TextEditUtil::View
    getter cursor : Cursor
    getter width : Int32 = 80
    getter height : Int32 = 24
    getter? focused : Bool = false
    getter? soft_wrap : Bool = true
    property keymap : Keymap
    property styles : Styles = Styles.new

    # Whether the gutter shows line numbers, with a marker at each line that starts a fold. A press on a marker
    # closes or opens its fold.
    property? show_line_numbers : Bool = true

    # Whether lines changed since the last `#mark_saved` get a mark.
    property? show_changes : Bool = true
    property? show_status : Bool = true

    @layout : TextEditUtil::Layout
    @prompt : Prompt?
    @pending : Pending?
    @register : Char?
    @message : String?
    @count = 0
    @top : TextEditUtil::Layout::Place = {0, 0}
    @left = 0
    @shown : TextEditUtil::Buffer
    @saved = {} of TextEditUtil::Buffer => Int32
    @folds = {} of TextEditUtil::Buffer => Folds
    # The hidden lines the layout was given last.
    @hidden : Array(Range(Int32, Int32))?
    @colors : Colors?
    @marks : Marks?
    @highlighter : Markdown::Highlighter?
    @selecting = TUI::TextSelection(TextEditUtil::Coord).new
    @edge = TUI::EdgeScroll.new

    # Returns the name or path of the theme syntax colors come from.
    getter theme : String

    # Returns an editor of *session*, which the caller may share with other code.
    def initialize(@session : TextEditUtil::View, *, @keymap : Keymap = Keymap.modal, @cursor : Cursor = Cursor.new, @theme : String = "dark")
      @shown = @session.buffer
      @layout = TextEditUtil::Layout.new(@shown)
      @saved.compare_by_identity
      @saved[@shown] = @shown.timestamp.to_i
      @folds.compare_by_identity
    end

    # Returns an editor of *text*.
    def self.new(text : String, *, keymap : Keymap = Keymap.modal, theme : String = "dark") : self
      editor = TextEditUtil::Editor.new
      new(editor.open_view(editor.buffers.create("text", text)), keymap: keymap, theme: theme)
    end

    # Returns an empty editor.
    def self.new(*, keymap : Keymap = Keymap.modal, theme : String = "dark") : self
      new("", keymap: keymap, theme: theme)
    end

    # Returns an editor of the file at *path*, empty when there is no such file yet. Raises when it cannot be read.
    def self.open(path : String | Path, *, keymap : Keymap = Keymap.modal, theme : String = "dark") : self
      editor = TextEditUtil::Editor.new
      new(editor.open_view(editor.buffers.open(path.to_s)), keymap: keymap, theme: theme)
    end

    # Returns the text, which always ends in a newline.
    def value : String
      buffer.to_s
    end

    # Replaces the text in one undo step and moves to its start.
    def value=(text : String) : String
      end_insertion
      buffer.replace(TextEditUtil::Coord.new(0, 0)...buffer.end_coord, text.ends_with?('\n') ? text : "#{text}\n")
      @session.run(TextEditUtil::Actions::CommitUndoGroup.new)
      select_range(TextEditUtil::Coord.new(0, 0))
      folds.open_all
      @top = {0, 0}
      @left = 0
      text
    end

    # Sets the language used for syntax colors, such as `"crystal"`; nil turns
    # them off. A language without an installed grammar leaves the text plain.
    def language=(name : String?) : String?
      buffer[TextEditUtil::Options::FILETYPE] = name
    end

    # Returns whether the text differs from when it was last saved.
    def modified? : Bool
      buffer.modified?
    end

    # Declares the current text saved.
    def mark_saved : Nil
      buffer.notify_saved
      @saved[buffer] = buffer.timestamp.to_i
    end

    # Changes the theme syntax colors come from. Raises `Calamus::Error` when there is no such theme.
    def theme=(name : String) : String
      @highlighter = highlighter(name)
      @colors = nil
      @theme = name
    end

    # Shows *text* in the status line until the next key.
    def message=(text : String?) : String?
      @message = text
    end

    # Returns whether the next key starts a new command, rather than being
    # typed text, an answer to a prompt or the rest of a longer command.
    def idle? : Bool
      !inserting? && @prompt.nil? && @pending.nil? && @count == 0 && @register.nil?
    end

    # Returns the first line on screen, counted from 0.
    def top_line : Int32
      arrange
      @top[0]
    end

    # Moves the cursor to *line* and the character *column*, both counted from 0, and scrolls the line to the top.
    # Opens the folds that hide it.
    def goto_line(line : Int32, column : Int32 = 0) : Nil
      arrange
      line = line.clamp(0, @layout.line_count - 1)
      text = buffer[line].chomp
      column = column.clamp(0, Math.max(text.size - 1, 0))
      select_range(TextEditUtil::Coord.new(line, text.char_index_to_byte_index(column) || 0))
      # Opens the fold around the line first.
      arrange
      @top = @layout.clamp({line, 0})
    end

    # Returns whether typed text goes into the buffer.
    def inserting? : Bool
      !@session.insert_mode.nil?
    end

    # Sets the columns of the whole widget, frame included.
    def width=(width : Int32) : Int32
      @width = Math.max(width, 1)
      follow
      @width
    end

    # Sets the rows of the whole widget, frame and status line included.
    def height=(height : Int32) : Int32
      @height = Math.max(height, 1)
      follow
      @height
    end

    def soft_wrap=(wrap : Bool) : Bool
      @soft_wrap = wrap
      @top = {@top[0], 0}
      follow
      wrap
    end

    def focus : TUI::Cmd?
      @focused = true
      @cursor.focus
    end

    def blur : Nil
      @focused = false
      @selecting.clear
      @edge.stop
      @cursor.blur
    end

    # Handles *msg*. Keys and pasted text are ignored without focus; mouse
    # positions count from the widget's top left corner.
    def update(msg : TUI::Msg) : TUI::Cmd?
      case msg
      when TUI::KeyMsg
        return unless focused?
        cmd = press(msg)
        TUI.batch(cmd, @cursor.reset_blink)
      when TUI::PasteMsg
        paste(msg.text, msg) if focused?
      when ClipboardMsg
        paste(msg.text, msg) if focused?
      when TUI::MouseMsg
        mouse(msg)
      when TUI::EdgeScroll::TickMsg
        @edge.update(msg) { |rows| drag_past_edge(rows) }
      else
        TUI.batch(@cursor.update(msg), @prompt.try(&.input.update(msg)))
      end
    end

    def view : String
      arrange
      @styles.base.render(String.build { |io| draw(io) })
    end

    def pointer_shape(x : Int32, y : Int32) : VTUtil::PointerShape
      arrange
      return VTUtil::PointerShape::Pointer if marker_at(x - @styles.base.frame_left, y - @styles.base.frame_top)
      0 <= y - @styles.base.frame_top < text_height ? VTUtil::PointerShape::Text : VTUtil::PointerShape::Default
    end

    # Returns the terminal's cursor at the main cursor or in the open prompt,
    # or `nil` when it is out of view or the cursor is drawn.
    def text_cursor : TUIUtil::TextCursor?
      left, top = @styles.base.frame_left, @styles.base.frame_top
      if prompt = @prompt
        return unless show_status?
        return prompt.input.text_cursor.try(&.offset(left, top + text_height))
      end
      return unless focused? && @cursor.terminal?
      arrange
      place = @layout.place(main.cursor)
      return unless y = visible_rows.index(place)
      x = cursor_offset(place) - @left
      return unless 0 <= x <= text_width
      @cursor.at(left + gutter_width + x, top + y, bar: inserting?)
    end

    # Inserts *text* at the place *x* cells right and *y* lines down in the view.
    def drop(text : String, x : Int32, y : Int32) : TUI::Cmd?
      arrange
      select_range(coord_at(x - @styles.base.frame_left - gutter_width,
        (y - @styles.base.frame_top).clamp(0, text_height - 1)))
      paste(text, TUI::PasteMsg.new(text))
    end

    private def buffer : TextEditUtil::Buffer
      @session.buffer
    end

    private def main : TextEditUtil::Selection
      @session.selections.main
    end

    # Geometry

    private def inner_width : Int32
      Math.max(@width - @styles.base.horizontal_frame_size, 1)
    end

    private def text_height : Int32
      Math.max(@height - @styles.base.vertical_frame_size - (show_status? ? 1 : 0), 1)
    end

    private def gutter_width : Int32
      width = show_changes? ? 1 : 0
      width += number_width + 1 if show_line_numbers?
      width += FOLD_WIDTH if fold_markers?
      # A gutter that leaves no room for text is not drawn.
      width + 2 > inner_width ? 0 : width
    end

    private def fold_markers? : Bool
      show_line_numbers? && folds.available?
    end

    private def number_width : Int32
      Math.max(@layout.line_count.to_s.size, 2)
    end

    # One column stays free for the cursor behind the last character.
    private def text_width : Int32
      Math.max(inner_width - gutter_width - 1, 1)
    end

    # Brings the layout up to date with the buffer, which others may change.
    private def arrange : Nil
      show_buffer unless @shown.same?(buffer)
      folds.update(typing: inserting?)
      hide_folded
      reveal_selections
      @layout.prepare(text_width, soft_wrap?, @session[TextEditUtil::Options::TABSTOP].to_i)
      @top = @layout.clamp(@top)
    end

    # Commands such as going to a definition put another buffer in the view.
    private def show_buffer : Nil
      @shown = buffer
      @layout = TextEditUtil::Layout.new(@shown)
      @saved[@shown] ||= @shown.timestamp.to_i
      @colors = nil
      @marks = nil
      @hidden = nil
      @top = {0, 0}
      @left = 0
    end

    private def follow : Nil
      arrange
      place = @layout.place(main.cursor)
      if place < @top
        @top = place
      elsif place > @layout.advance(@top, text_height - 1)
        @top = @layout.advance(place, 1 - text_height)
      end
      follow_column(place)
    end

    private def follow_column(place : TextEditUtil::Layout::Place) : Nil
      return @left = 0 if soft_wrap?

      row = @layout.row(place)
      cell = row.cells[row.cell_index(main.cursor.column.to_i)]
      if cell.col < @left
        @left = cell.col
      elsif cell.col + cell.width > @left + text_width
        @left = cell.col + cell.width - text_width
      end
    end

    # Folds

    private def folds : Folds
      @folds[buffer] ||= Folds.new(buffer)
    end

    private def hide_folded : Nil
      hidden = folds.hidden
      return if hidden.same?(@hidden)
      @hidden = @layout.hidden = hidden
    end

    # Opens the folds that hide an end of a selection.
    private def reveal_selections : Nil
      return if @layout.hidden.empty?
      @session.selections.each do |selection|
        {selection.anchor, selection.cursor}.each do |coord|
          line = coord.line.to_i
          folds.reveal(line) if @layout.hidden?(line)
        end
      end
      hide_folded
    end

    private def toggle_fold(line : Int32) : Nil
      if folds.closed?(line)
        folds.open(line)
      elsif fold = folds.at?(line)
        if inserting? && @session.selections.any? { |selection| fold.includes?(selection.cursor.line.to_i) }
          end_insertion
          arrange
        end
        folds.close(line)
        leave_folded
      end
    end

    # Closes or opens the fold that starts at the cursor's line, or else closes the one around it.
    private def toggle_fold : Nil
      arrange
      line = main.cursor.line.to_i
      line = folds.around(line) unless folds.closed?(line)
      line ? toggle_fold(line) : (@message = "no fold here")
      follow
    end

    private def close_folds : Nil
      arrange
      return @message = "no folds" if folds.empty?
      folds.close_all
      leave_folded
      follow
    end

    private def open_folds : Nil
      folds.open_all
      follow
    end

    # Moves the selections out of the lines hidden by a fold just closed, to the line that stands for them.
    private def leave_folded : Nil
      hide_folded
      list = @session.selections
      return unless list.any? { |selection| hidden?(selection.anchor) || hidden?(selection.cursor) }
      list.map! do |selection|
        line = selection.cursor.line.to_i
        cursor = lines_away(selection.cursor_and_target, @layout.shown_line(line) - line)
        anchor = hidden?(selection.anchor) ? cursor.coord : selection.anchor
        TextEditUtil::Selection.new(anchor, cursor).as(TextEditUtil::Selection)
      end
    end

    private def hidden?(coord : TextEditUtil::Coord) : Bool
      @layout.hidden?(coord.line.to_i)
    end

    private def lines_away(from : TextEditUtil::CoordAndTarget, lines : Int32, *, line_end : Bool = false) : TextEditUtil::CoordAndTarget
      return from if lines == 0
      buffer.offset_coord(from, lines, @session[TextEditUtil::Options::TABSTOP], line_end: line_end)
    end

    # Returns the selections *action* leads to when it moves by lines and closed folds are in the text, which count as
    # one line; nil otherwise.
    private def move_over_folds(action : TextEditUtil::Action) : TextEditUtil::SelectionList?
      return unless move = line_move(action)
      arrange
      return if @layout.hidden.empty?

      lines, extending, line_end = move
      list = @session.selections.dup
      list.map! do |selection|
        line = selection.cursor.line.to_i
        cursor = lines_away(selection.cursor_and_target, shown_lines_away(line, lines) - line, line_end: line_end)
        anchor = extending ? selection.anchor : cursor.coord
        TextEditUtil::Selection.new(anchor, cursor, captures: selection.captures).as(TextEditUtil::Selection)
      end
    end

    # Returns how many lines *action* moves down, whether it extends, and whether it may end behind the last character.
    private def line_move(action : TextEditUtil::Action) : {Int32, Bool, Bool}?
      case action
      when TextEditUtil::Actions::MoveCursor
        count = Math.max(action.count, 1)
        case action.direction
        when .up?   then {-count, action.extend, false}
        when .down? then {count, action.extend, false}
        end
      when TextEditUtil::Actions::MoveInsertCursor
        count = Math.max(action.count, 1)
        case action.motion
        when .up?   then {-count, false, true}
        when .down? then {count, false, true}
        end
      end
    end

    private def shown_lines_away(line : Int32, count : Int32) : Int32
      count.abs.times do
        following = count < 0 ? @layout.line_before(line) : @layout.line_after(line)
        return line unless following
        line = following
      end
      line
    end

    # Returns the line whose fold marker is at the cell *x*, *y* inside the frame.
    private def marker_at(x : Int32, y : Int32) : Int32?
      return unless fold_markers? && y >= 0
      return unless 0 < gutter_width - x <= FOLD_WIDTH
      line, row = visible_rows[y]? || return
      line if row == 0 && folds.at?(line)
    end

    # Keys

    private def press(msg : TUI::KeyMsg) : TUI::Cmd?
      @message = nil
      key = msg.key
      if prompt = @prompt
        press_prompt(prompt, msg)
      elsif pending = @pending
        @pending = nil
        finish(pending, key)
      elsif inserting?
        if effect = @keymap[key.to_s, insert: true]?
          apply(effect, 0)
        elsif !key.ctrl? && !key.alt? && !key.text.empty?
          run(TextEditUtil::Actions::Type.new(key.text))
        end
      elsif digit = count_digit(key)
        @count = Math.min(@count.to_i64 * 10 + digit, 1_000_000).to_i
        nil
      else
        count, @count = @count, 0
        if effect = @keymap[key.to_s]?
          apply(effect, count)
        else
          @register = nil
        end
      end
    end

    private def count_digit(key : TUI::Key) : Int32?
      name = key.to_s
      return unless name.size == 1
      digit = name[0].to_i?
      digit unless digit == 0 && @count == 0
    end

    private def apply(effect : Keymap::Effect, count : Int32) : TUI::Cmd?
      case effect
      in Command
        command(effect, count)
      in Registered
        register = @register || effect.default
        @register = nil
        run(effect.build.call(count, register))
      in TextEditUtil::Keys::Ask
        ask(effect, count)
      in TextEditUtil::Keys::CharAct
        @pending = Pending.new(effect, count)
        nil
      in TextEditUtil::Keys::Act
        @register = nil
        run(effect.call(count))
      end
    end

    private def ask(ask : TextEditUtil::Keys::Ask, count : Int32) : TUI::Cmd?
      if !ask.jump?
        input = PromptInput.new(Cursor.new(@cursor.mode, terminal: @cursor.terminal?))
        input.prompt = ask.label
        input.prompt_style = Style.new.foreground("240")
        @prompt = Prompt.new(ask, count, input)
        input.focus
      elsif count > 0
        run(TextEditUtil::Actions::GotoLine.new(count - 1, ask.goto_extend?))
      else
        @pending = Pending.new(ask, count)
        nil
      end
    end

    private def press_prompt(prompt : Prompt, msg : TUI::KeyMsg) : TUI::Cmd?
      case msg.key.to_s
      when "enter", "shift+enter"
        @prompt = nil
        guard { @session.run(prompt.ask.action(prompt.input.value, prompt.count)) }
        follow
        nil
      when "esc", "ctrl+c"
        @prompt = nil
      else
        prompt.input.update(msg)
      end
    end

    # Gives the key that *pending* waited for to it.
    private def finish(pending : Pending, key : TUI::Key) : TUI::Cmd?
      char = pressed_char(key)
      return unless char

      case effect = pending.effect
      in Command
        if effect.register?
          @register = char
        elsif motion = TextEditUtil::Keys::VIEW[char]?
          view_motion(motion, Math.max(pending.count, 1))
        end
        nil
      in TextEditUtil::Keys::Ask
        TextEditUtil::Keys::GOTO[char]?.try do |target|
          run(TextEditUtil::Actions::Goto.new(target, effect.goto_extend?))
        end
      in TextEditUtil::Keys::CharAct
        guard { effect.call(pending.count, char) }.try { |action| run(action) }
      end
    end

    private def pressed_char(key : TUI::Key) : Char?
      return if key.ctrl? || key.alt?
      case key.to_s
      when "space"                then ' '
      when "enter", "shift+enter" then '\n'
      when "tab"                  then '\t'
      else
        text = key.text
        text[0] if text.size == 1
      end
    end

    private def run(*actions : TextEditUtil::Action) : TUI::Cmd?
      moved = actions.size == 1 ? move_over_folds(actions.first) : nil
      guard { @session.run(*actions) }
      @session.selections = moved if moved
      if inserting? && !actions.any? { |action| completes?(action) }
        guard { @session.run(TextEditUtil::Actions::UpdateCompletion.new) }
      end
      follow
      nil
    end

    # Two checks, as a union of the two classes would match every action.
    private def completes?(action : TextEditUtil::Action) : Bool
      action.is_a?(TextEditUtil::Actions::SelectCandidate) || action.is_a?(TextEditUtil::Actions::ExplicitComplete)
    end

    # Shows what went wrong in the status line.
    private def guard(&)
      yield
    rescue e : TextEditUtil::Keys::Failure
      @message = e.message.presence || "nothing selected"
      nil
    end

    private def command(command : Command, count : Int32) : TUI::Cmd?
      times = Math.max(count, 1)
      case command
      in .page_down?         then page(times * Math.max(text_height - 2, 1))
      in .page_up?           then page(-times * Math.max(text_height - 2, 1))
      in .half_down?         then page(times * Math.max(text_height // 2, 1))
      in .half_up?           then page(-times * Math.max(text_height // 2, 1))
      in .line_down?         then scroll(times, drag_cursor: true)
      in .line_up?           then scroll(-times, drag_cursor: true)
      in .view?, .register?  then @pending = Pending.new(command, count)
      in .wrap?              then self.soft_wrap = !soft_wrap?
      in .toggle_fold?       then toggle_fold
      in .close_folds?       then close_folds
      in .open_folds?        then open_folds
      in .copy?              then return copy
      in .paste_clipboard?   then return Clipboard.paste_cmd
      in .complete_next?     then return candidates? ? select_candidate(1) : run(TextEditUtil::Actions::Type.new(indentation))
      in .complete_previous? then return candidates? ? select_candidate(-1) : nil
      end
      nil
    end

    private def candidates? : Bool
      @session.completion.try { |completion| !completion.candidates.empty? } || false
    end

    private def select_candidate(step : Int32) : TUI::Cmd?
      run(TextEditUtil::Actions::SelectCandidate.new(step))
    end

    private def indentation : String
      width = @session[TextEditUtil::Options::INDENTWIDTH].to_i
      width == 0 || @session[TextEditUtil::Options::ALIGNTAB] ? "\t" : " " * width
    end

    # Clipboard

    private def copy : TUI::Cmd?
      text = @session.selections.contents.join('\n', &.chomp)
      text += "\n" if @session.selections.main.max.column.to_i == buffer[main.max.line].bytesize - 1
      @message = "copied"
      Clipboard.copy_cmd(text)
    end

    private def paste(text : String, msg : TUI::Msg) : TUI::Cmd?
      if prompt = @prompt
        return prompt.input.update(msg)
      end
      return if text.empty?

      @message = nil
      @pending = nil
      type = TextEditUtil::Actions::Type.new(text.gsub("\r\n", "\n").tr("\r", "\n"))
      if inserting?
        run(type)
      else
        run(TextEditUtil::Actions::EnterInsert.new, type, TextEditUtil::Actions::ExitInsert.new)
      end
    end

    # Moving the window

    private def page(rows : Int32) : Nil
      arrange
      place = @layout.place(main.cursor)
      @top = @layout.advance(@top, rows)
      move_to(@layout.advance(place, rows), cursor_offset(place))
      follow
    end

    private def scroll(rows : Int32, *, drag_cursor : Bool) : Nil
      arrange
      @top = @layout.advance(@top, rows)
      keep_cursor_visible if drag_cursor
    end

    # Moves the cursor to the nearest row on screen.
    private def keep_cursor_visible : Nil
      place = @layout.place(main.cursor)
      bottom = @layout.advance(@top, text_height - 1)
      target = place.clamp(@top, bottom)
      move_to(target, cursor_offset(place)) unless target == place
    end

    private def view_motion(motion : TextEditUtil::Keys::ViewMotion, count : Int32) : Nil
      arrange
      place = @layout.place(main.cursor)
      case motion
      in .center? then @top = @layout.advance(place, -(text_height // 2))
      in .top?    then @top = place
      in .bottom? then @top = @layout.advance(place, 1 - text_height)
      in .down?   then scroll(count, drag_cursor: true)
      in .up?     then scroll(-count, drag_cursor: true)
      in .left?   then shift(-count)
      in .right?  then shift(count)
      end
    end

    private def shift(columns : Int32) : Nil
      return if soft_wrap?

      @left = Math.max(@left + columns, 0)
      place = @layout.place(main.cursor)
      offset = cursor_offset(place)
      target = offset.clamp(@left, @left + text_width - 1)
      move_to(place, target) unless target == offset
    end

    # Columns between the start of the row at *place* and the cursor.
    private def cursor_offset(place : TextEditUtil::Layout::Place) : Int32
      row = @layout.row(place)
      row.cells[row.cell_index(main.cursor.column.to_i)].col - row.col
    end

    private def move_to(place : TextEditUtil::Layout::Place, offset : Int32) : Nil
      select_range(coord_in(place, offset))
    end

    private def coord_in(place : TextEditUtil::Layout::Place, offset : Int32) : TextEditUtil::Coord
      row = @layout.row(place)
      TextEditUtil::Coord.new(place[0], row.cell_at(row.col + Math.max(offset, 0)).byte)
    end

    private def select_range(anchor : TextEditUtil::Coord, cursor : TextEditUtil::Coord = anchor) : Nil
      selection = TextEditUtil::Selection.new(anchor, cursor)
      @session.selections = TextEditUtil::SelectionList.new(buffer, selection)
    end

    private def end_insertion : Nil
      @session.run(TextEditUtil::Actions::ExitInsert.new) if inserting?
    end

    # Mouse

    private def mouse(msg : TUI::MouseMsg) : TUI::Cmd?
      return wheel(msg) if msg.wheel?

      arrange
      msg = msg.at(msg.x - @styles.base.frame_left - gutter_width, msg.y - @styles.base.frame_top)
      if msg.press?
        return unless msg.button.left? && 0 <= msg.y < text_height
        if line = marker_at(msg.x + gutter_width, msg.y)
          toggle_fold(line)
          return arrange
        end
        start_press(msg)
      end

      result = @selecting.handle(msg, coord_at(msg.x, msg.y.clamp(0, text_height - 1))) { |coord, unit| unit_around(coord, unit) }
      case result
      in .ignored?
        nil
      in .started?
        show_selecting
        nil
      in .extended?
        show_selecting
        follow_column(@layout.place(main.cursor))
        # The margin counts at the top only, where the view can touch the edge of the screen.
        @edge.drag(msg, text_height + @edge.margin) if msg.motion?
      in .finished?, .clicked?
        @edge.stop
      end
    end

    private def wheel(msg : TUI::MouseMsg) : Nil
      columns, rows = msg.wheel_steps
      if columns != 0 && !soft_wrap?
        arrange
        shift(columns * WHEEL_COLUMNS)
      elsif !msg.button.wheel_left? && !msg.button.wheel_right?
        scroll((rows + columns) * WHEEL_ROWS, drag_cursor: false)
      end
    end

    private def start_press(msg : TUI::MouseMsg) : Nil
      @pending = nil
      @count = 0
      end_insertion
      # Keys may have moved the selection since the last click.
      @selecting.place(main.anchor) if msg.shift?
      # A drag that starts in the first row stays there without scrolling.
      @edge.margin = msg.y == 0 ? 0 : 1
    end

    private def drag_past_edge(rows : Int32) : Nil
      arrange
      @top = @layout.advance(@top, rows)
      @selecting.drag_to(coord_at(@edge.x, @edge.y.clamp(0, text_height - 1))) { |coord, unit| unit_around(coord, unit) }
      show_selecting
      follow_column(@layout.place(main.cursor))
    end

    private def show_selecting : Nil
      anchor, head = @selecting.anchor, @selecting.head
      select_range(anchor, head) if anchor && head
    end

    private def unit_around(coord : TextEditUtil::Coord, unit : TUI::TextSelection::Unit) : {TextEditUtil::Coord, TextEditUtil::Coord}
      unit.word? ? word_around(coord) : line_around(coord)
    end

    private def coord_at(x : Int32, y : Int32) : TextEditUtil::Coord
      coord_in(@layout.advance(@top, y), Math.max(x, 0) + @left)
    end

    private def line_around(coord : TextEditUtil::Coord) : {TextEditUtil::Coord, TextEditUtil::Coord}
      line = coord.line
      {TextEditUtil::Coord.new(line, 0), TextEditUtil::Coord.new(line, buffer[line].bytesize - 1)}
    end

    private def word_around(coord : TextEditUtil::Coord) : {TextEditUtil::Coord, TextEditUtil::Coord}
      first, last = Calamus.word_bounds(buffer[coord.line], coord.column.to_i)
      {TextEditUtil::Coord.new(coord.line, first), TextEditUtil::Coord.new(coord.line, last)}
    end

    # Drawing

    private def draw(io : IO) : Nil
      rows = visible_rows
      lines = draw_rows(rows)
      draw_candidates(lines)
      lines.join(io, '\n')
      return unless show_status?
      io << '\n'
      draw_status(io)
    end

    # The rows on screen, fewer than the height when the text ends before.
    private def visible_rows : Array(TextEditUtil::Layout::Place)
      rows = [@top]
      while rows.size < text_height
        place = @layout.advance(rows.last, 1)
        break if place == rows.last
        rows << place
      end
      rows
    end

    private def draw_rows(rows : Array(TextEditUtil::Layout::Place)) : Array(String)
      runs = line_runs(rows)
      colors = colors(runs)
      overlays = overlays(runs)
      marks = marks()
      looks = {
        Overlay::Selection       => prefix(@styles.selection),
        Overlay::MainSelection   => prefix(@styles.main_selection),
        Overlay::SelectionCursor => prefix(@styles.selection_cursor),
      }
      @cursor.text_style = @styles.main_selection
      lines = rows.map do |place|
        String.build do |io|
          draw_gutter(io, place, marks)
          draw_text(io, place, colors[place[0]]?, overlays[place[0]]?, looks)
        end
      end
      while lines.size < text_height
        lines << String.build do |io|
          io << @styles.end_of_buffer.inherit(@styles.base).inline.render("~") << " " * (inner_width - 1)
        end
      end
      lines
    end

    # Returns the lines of *rows* as runs without a gap, which closed folds leave.
    private def line_runs(rows : Array(TextEditUtil::Layout::Place)) : Array(Range(Int32, Int32))
      runs = [] of Range(Int32, Int32)
      rows.each do |(line, _)|
        if (last = runs.last?) && line <= last.end + 1
          runs[-1] = last.begin..line
        else
          runs << (line..line)
        end
      end
      runs
    end

    # Returns the escape sequence that switches *style* on.
    private def prefix(style : Style) : String
      style.inline.render("x").partition('x')[0]
    end

    private def look(style : Style, text : String) : String
      style.inherit(@styles.base).inline.render(text)
    end

    private def draw_gutter(io : IO, place : TextEditUtil::Layout::Place, marks : Hash(Int32, Mark)) : Nil
      return if gutter_width == 0

      line, row = place
      if show_changes?
        case row == 0 || !marks[line]?.try(&.deleted?) ? marks[line]? : nil
        in Nil       then io << ' '
        in .added?   then io << look(@styles.added, "│")
        in .changed? then io << look(@styles.changed, "│")
        in .deleted? then io << look(@styles.deleted, "▔")
        end
      end
      return unless show_line_numbers?
      number = row == 0 ? (line + 1).to_s : ""
      style = line == main.cursor.line.to_i ? @styles.cursor_line_number : @styles.line_number
      io << look(style, number.rjust(number_width)) << ' '
      return unless fold_markers?
      marker = folds.closed?(line) ? "▸" : "▾" if row == 0 && folds.at?(line)
      io << (marker ? look(@styles.fold, marker) : " ") << ' '
    end

    # Returns what stands behind the last row of a closed fold's first line, or an empty string.
    private def fold_label(place : TextEditUtil::Layout::Place) : String
      line, row = place
      return "" unless folds.closed?(line) && row == @layout.rows(line).size - 1
      count = folds.at?(line).try(&.size) || 1
      "⋯ #{count - 1} #{count == 2 ? "line" : "lines"}"
    end

    private def draw_text(io : IO, place : TextEditUtil::Layout::Place, colors : Array(String)?, overlays : Array(Overlay)?, looks : Hash(Overlay, String)) : Nil
      row = @layout.row(place)
      bytes = buffer[place[0]].to_slice
      start = row.col + @left
      stop = start + text_width + 1
      col = start
      active = ""
      (row.first...row.last).each do |index|
        cell = row.cells[index]
        next if cell.col + cell.width <= start
        break if cell.col + cell.width > stop

        overlay = overlays.try(&.[index]) || Overlay::None
        overlay = Overlay::None if overlay.cursor? && bare_cursor?
        look = colors.try(&.[index]) || ""
        look += looks[overlay]? || ""
        if look != active || overlay.cursor?
          io << Ansi::RESET unless active.empty?
          io << look unless overlay.cursor?
          active = overlay.cursor? ? "" : look
        end

        # A wide cell cut by the left edge shows as blanks.
        width = cell.col + cell.width - col
        text = cell_text(cell, bytes, width)
        if overlay.cursor?
          # The cursor on a tab takes its first column only.
          @cursor.char = cell.symbol ? text[0, 1] : text
          io << @cursor.view
          io << text[1..] if cell.symbol
        else
          io << text
        end
        col += width
      end
      io << Ansi::RESET unless active.empty?
      label = Ansi.truncate(fold_label(place), Math.max(stop - col, 0))
      io << look(@styles.fold, label) unless label.empty?
      io << " " * Math.max(stop - col - Ansi.width(label), 0)
    end

    # Whether the terminal's bar stands alone before the main cursor's cell.
    private def bare_cursor? : Bool
      @cursor.terminal? && inserting? && main.min == main.max
    end

    private def cell_text(cell : TextEditUtil::Layout::Cell, bytes : Bytes, width : Int32) : String
      if width < cell.width || cell.size == 0
        " " * width
      elsif symbol = cell.symbol
        symbol.to_s.ljust(width)
      else
        String.new(bytes[cell.byte, cell.size])
      end
    end

    private def overlays(runs : Array(Range(Int32, Int32))) : Hash(Int32, Array(Overlay))
      first, last = runs.first.begin, runs.last.end
      result = {} of Int32 => Array(Overlay)
      main_index = @session.selections.main_index.to_i
      index = 0
      @session.selections.each do |selection|
        is_main = index == main_index
        index += 1
        from, to = selection.min, selection.max
        next if to.line.to_i < first || from.line.to_i > last

        cover = is_main ? Overlay::MainSelection : Overlay::Selection
        runs.each do |run|
          (Math.max(from.line.to_i, run.begin)..Math.min(to.line.to_i, run.end)).each do |line|
            start = line == from.line.to_i ? from.column.to_i : 0
            stop = line == to.line.to_i ? to.column.to_i : Int32::MAX
            paint(result, line, start, stop, cover)
          end
        end
        cursor = selection.cursor
        if first <= cursor.line.to_i <= last
          column = cursor.column.to_i
          paint(result, cursor.line.to_i, column, column, is_main ? Overlay::Cursor : Overlay::SelectionCursor)
        end
      end
      result
    end

    # Raises the cells of *line* that hold the bytes *start* to *stop* to *overlay*.
    private def paint(result : Hash(Int32, Array(Overlay)), line : Int32, start : Int32, stop : Int32, overlay : Overlay) : Nil
      cells = line_cells(line)
      covers = result[line] ||= Array(Overlay).new(cells.cells.size, Overlay::None)
      (cells.cell_index(start)..cells.cell_index(stop)).each do |index|
        covers[index] = overlay if overlay > covers[index]
      end
    end

    # All cells of *line* as one row.
    private def line_cells(line : Int32) : TextEditUtil::Layout::Row
      cells = @layout.rows(line).first.cells
      TextEditUtil::Layout::Row.new(cells, 0, cells.size)
    end

    private def colors(runs : Array(Range(Int32, Int32))) : Hash(Int32, Array(String))
      none = {} of Int32 => Array(String)
      syntax = buffer.syntax
      return none unless syntax

      key = {buffer.timestamp.to_i, runs, syntax.object_id}
      if (known = @colors) && known.key == key
        return known.lines
      end

      lines = none
      runs.each do |run|
        syntax.highlights(run).each do |highlight|
          style = highlighter.capture(highlight.name)
          next if style.empty?
          color(lines, highlight.range, style, run.begin, run.end)
        end
      end
      @colors = Colors.new(key, lines)
      lines
    rescue TreeSitter::Error
      {} of Int32 => Array(String)
    end

    private def color(lines : Hash(Int32, Array(String)), range : Range(TextEditUtil::Coord, TextEditUtil::Coord), style : String, first : Int32, last : Int32) : Nil
      from, to = range.begin, range.end
      (Math.max(from.line.to_i, first)..Math.min(to.line.to_i, last)).each do |line|
        start = line == from.line.to_i ? from.column.to_i : 0
        stop = line == to.line.to_i ? to.column.to_i : Int32::MAX
        next if stop <= start
        row = line_cells(line)
        styles = lines[line] ||= Array(String).new(row.cells.size, "")
        (row.cell_index(start)..row.cell_index(stop - 1)).each { |index| styles[index] = style }
      end
    end

    private def highlighter : Markdown::Highlighter
      @highlighter ||= highlighter(@theme)
    end

    private def highlighter(theme : String) : Markdown::Highlighter
      chroma = Markdown.styles(theme).code_block.chroma || Markdown.styles("dark").code_block.chroma
      Markdown::Highlighter.new(chroma.not_nil!)
    end

    # The lines changed since the text was saved.
    private def marks : Hash(Int32, Mark)
      none = {} of Int32 => Mark
      return none unless show_changes? && modified?

      saved = @saved[buffer]
      key = {buffer.timestamp.to_i, saved}
      if (known = @marks) && known.key == key
        return known.lines
      end

      last = @layout.line_count - 1
      lines = none
      buffer.line_modifications(saved).each do |change|
        line = change.new_line.to_i
        added = change.num_added.to_i
        removed = change.num_removed.to_i
        if added == 0
          lines[Math.min(line, last)] ||= Mark::Deleted
        else
          added.times { |i| lines[line + i] = i < removed ? Mark::Changed : Mark::Added }
        end
      end
      @marks = Marks.new(key, lines)
      lines
    end

    # Lays the completion list over the rows *lines*, next to the text it completes.
    private def draw_candidates(lines : Array(String)) : Nil
      completion = @session.completion
      return unless completion && focused? && inserting? && !completion.candidates.empty?

      place = @layout.place(completion.range.begin)
      row = visible_rows.index(place)
      return unless row

      list = completion.candidates
      selected = @session.selected_candidate.try(&.to_i)
      selected = nil if selected && selected >= list.size
      size = Math.min(list.size, MAX_CANDIDATES)
      below, above = text_height - row - 1, row
      size = Math.min(size, Math.max(below, above))
      return if size <= 0

      start = size <= below ? row + 1 : (size <= above ? row - size : row + 1)
      size = Math.min(size, text_height - start)
      first = selected ? (selected - size + 1).clamp(0, list.size - size) : 0
      shown = list[first, size].map { |candidate| Ansi.strip(candidate.text).gsub { |char| char.control? ? '·' : char } }
      width = Math.min(shown.max_of { |text| Ansi.width(text) }, MAX_CANDIDATE_WIDTH)
      width = Math.min(width + 2, inner_width)
      row_cells = @layout.row(place)
      offset = row_cells.cells[row_cells.cell_index(completion.range.begin.column.to_i)].col - row_cells.col
      x = (gutter_width + offset - @left - 1).clamp(0, inner_width - width)

      shown.each_with_index do |text, index|
        text = " #{Ansi.truncate(text, Math.max(width - 2, 0), "…")}"
        text += " " * Math.max(width - Ansi.width(text), 0)
        style = first + index == selected ? @styles.selected_candidate : @styles.candidate
        line = lines[start + index]
        lines[start + index] = String.build do |io|
          io << Ansi.truncate(line, x) << Ansi::RESET
          io << style.inline.render(Ansi.truncate(text, width))
          io << Ansi.cut(line, x + width, inner_width) << Ansi::RESET
        end
      end
    end

    private def draw_status(io : IO) : Nil
      width = inner_width
      right = " #{selections_label}#{main.cursor.line.to_i + 1}:#{cursor_column} "
      right = "" if Ansi.width(right) + 10 > width
      room = width - Ansi.width(right)

      left = if prompt = @prompt
               prompt.input.width = Math.max(room - Ansi.width(prompt.ask.label) - 1, 1)
               prompt.input.view
             else
               String.build do |line|
                 line << look(@styles.mode, inserting? ? " INSERT " : " NORMAL ")
                 line << ' ' << look(@styles.status, "[+]") if modified?
                 @session.recording.try { |register| line << ' ' << look(@styles.status, "recording @#{register}") }
                 line << ' ' << look(@styles.status, pending_label) unless pending_label.empty?
                 @message.try { |message| line << ' ' << look(@styles.message, message.lines.first? || "") }
               end
             end
      left = Ansi.truncate(left, room, "…")
      io << left << " " * Math.max(room - Ansi.width(left), 0) << look(@styles.status, right)
    end

    private def selections_label : String
      size = @session.selections.size
      size > 1 ? "#{size} selections  " : ""
    end

    private def cursor_column : Int32
      line = line_cells(main.cursor.line.to_i)
      line.cells[line.cell_index(main.cursor.column.to_i)].col + 1
    end

    # The keys typed so far of a command that is not complete yet.
    private def pending_label : String
      String.build do |io|
        @register.try { |register| io << '"' << register }
        io << @count if @count > 0
        if pending = @pending
          io << pending.count if pending.count > 0
          io << '…'
        end
      end
    end
  end
end
