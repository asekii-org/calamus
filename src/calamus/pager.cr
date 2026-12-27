require "compress/gzip"
require "texteditutil"
require "texteditutil/keys"
require "./tui"
require "./style"
require "./paint"
require "./word_bounds"
require "./render"
require "./widgets/viewport"
require "./widgets/help"
require "./widgets/help_pane"
require "./widgets/prompt_input"
require "./widgets/clipboard"
require "./pager/keymap"
require "./pager/screen"
require "./pager/commands"

module Calamus
  # Shows text one screen at a time, rendered or raw, with Kakoune's keys for moving, searching and selecting.
  #
  # ```
  # render = Calamus::Pager.renderer(text, "dark")
  # ```
  module Pager
    # Returns *text* without the overstrikes (`x`, backspace, `x`) that mark bold and underlined text in piped manuals.
    def self.drop_overstrikes(text : String) : String
      text.gsub(/.\x08/, "")
    end

    # Returns the text of the file at *path* for reading, unpacked when its name ends in `.gz`, or nil when no file is
    # there. Invalid UTF-8 is replaced, so the text must not be saved back. Raises `Error` when reading fails.
    def self.file(path : String) : String?
      return nil if path.includes?('\n') || !File.file?(path)
      text = File.open(path) do |io|
        path.ends_with?(".gz") ? Compress::Gzip::Reader.open(io, &.gets_to_end) : io.gets_to_end
      end
      text.valid_encoding? ? text : text.scrub
    rescue e : File::Error
      raise Error.new("unable to read #{path}: #{Calamus.reason(e)}")
    rescue e : IO::Error | Compress::Gzip::Error
      raise Error.new("unable to read #{path}: #{path.ends_with?(".gz") ? "invalid gzip data" : e.message}")
    end

    # Returns a proc that renders *content* as a document in *theme* for a width and a code fit. Raises `Error` for an
    # unknown theme.
    def self.renderer(content : String, theme : String) : Proc(Int32, Markdown::CodeFit, Markdown::Layout)
      styles = Markdown.styles(theme)
      root : Markdown::Node? = nil
      ->(width : Int32, fit : Markdown::CodeFit) do
        tree = root
        unless tree
          tree = Markdown.parse(content)
          root = tree
        end
        layout = Markdown::Renderer.new(styles, width, fit: fit).layout(tree)
        Markdown::Layout.new(layout.text.rstrip('\n'), layout.blocks, layout.anchors)
      end
    end

    # The content in a read-only buffer, one buffer line per row the pager shows, driven by Kakoune's
    # keys and the mouse.
    class Model < TUI::Model
      @focused = true
      CONFIRM  = Widgets::Binding.new(%w(enter shift+enter), "enter", "confirm")
      CANCEL   = Widgets::Binding.new(%w(ctrl+c ctrl+d esc), "esc", "cancel")
      COMPLETE = Widgets::Binding.new(%w(tab), "tab", "complete")
      ABORT    = Widgets::Binding.new(%w(ctrl+c), "ctrl+c", "abort")

      # The keys the footer lists.
      FOOTER = [
        Widgets::Binding.new(%w(h), "hjkl", "move"),
        Widgets::Binding.new(%w(/), "/", "search"),
        Widgets::Binding.new(%w(n), "n", "next"),
        Widgets::Binding.new(%w(y), "y", "copy"),
        Widgets::Binding.new(%w(f1), "f1", "help"),
        Widgets::Binding.new(%w(q), "q", "quit"),
      ]

      # A cell of the scrollbar's thumb, drawn over the frame.
      SCROLL_THUMB = "┃"

      # The width of the line number gutter, `"     │ "`.
      GUTTER = 7

      @help = Widgets::Help.new
      @input = Widgets::PromptInput.new
      # The key whose prompt is open, with the count typed before it.
      @prompt : TextEditUtil::Keys::Ask | Command | Nil = nil
      @prompt_count = 0
      # The key that waits for a character, with the count typed before it.
      @pending : TextEditUtil::Keys::CharAct | TextEditUtil::Keys::Ask | Command | Nil = nil
      @pending_count = 0
      @count = 0
      @message : String? = nil
      @help_pane = HelpPane.new
      @term_width = 0
      @term_height = 0
      @buffers = 0
      @editor = TextEditUtil::Editor.new
      @selecting = TUI::TextSelection(TextEditUtil::Coord).new
      @edge = TUI::EdgeScroll.new
      # The cell of the scrollbar's thumb that a drag holds.
      @grabbed : Int32? = nil
      @view : TextEditUtil::View
      # Each buffer line as drawn and as text, the content line it comes from, and for a code line its layout and
      # block.
      @styled = [] of String
      @plain = [] of String
      @row_lines = [] of Int32
      @line_code = [] of Markdown::CodeLine?
      # The columns of each buffer line that a code block's indent takes, which `y` leaves out.
      @line_prefix = [] of Int32
      @line_block = [] of Int32
      @blocks = [] of Markdown::CodeBlock
      # How far each code block scrolls sideways and, boxed, down.
      @shifts = [] of Int32
      @tops = [] of Int32
      @longest = 0
      # The screen rows, the screen row of each buffer line (-1 when a box hides it), the first row in view and
      # how far the text scrolls sideways with wrapping off.
      @screen = [] of ScreenRow
      @screen_of_line = [] of Int32
      @top = 0
      @x = 0
      # The buffer lines a fold spans, the first of them its box shows, and the fold of each buffer line.
      @fold_rows = [] of {Int32, Int32}
      @fold_tops = [] of Int32
      @line_fold = [] of Int32

      # Keys handled before the pager's own, by key name; each gets the count typed before it.
      property extra_keys = {} of String => Proc(Int32, TUI::Cmd?)
      # Text objects added to those after `alt+i` and `alt+a`, by the character that names them; each gets whether
      # the object is inner and returns the content lines to select, or nil for none.
      property extra_objects = {} of Char => Proc(Bool, Range(Int32, Int32)?)
      # Sections the help pane lists after the pager's own: a title, then key and description pairs.
      property extra_help = [] of {String, Array({String, String})}
      # The commands the `:` prompt runs; others can add theirs or replace the pager's.
      getter commands = CommandTable.new
      # The keys the footer lists.
      property footer_keys : Array(Widgets::Binding) = FOOTER
      # Returns replacement footer text, or nil to use the usual footer.
      property footer_override : Proc(String?)? = nil

      # Returns whether prompts use the terminal's own cursor instead of a drawn one.
      property? terminal_cursor : Bool = false
      # Ranges of content lines, from 0, that show in a box of at most `#fold_height` rows scrolling with the
      # cursor; a change shows with the next `#content=`.
      property folds = [] of Range(Int32, Int32)
      # The most rows the box of a fold shows; 0 for half the view.
      property fold_height = 0
      # Returns whether a scrollbar shows on the right side of the frame while the text is longer than the view. It
      # can be dragged; without a frame there is none.
      property? scrollbar : Bool = false

      @layout : Markdown::Layout?

      # *render* returns *source* rendered as a document for a width and code fit; the pager starts *rendered* or
      # raw.
      def initialize(@viewport : Widgets::Viewport, @source : String,
                     @render : Proc(Int32, Markdown::CodeFit, Markdown::Layout), *, @match_style : Style,
                     @match_highlight_style : Style, @rendered : Bool = false, @show_line_numbers : Bool = false,
                     @line_number_style : Style = Style.new, @soft_wrap : Bool = true,
                     @code_mode : CodeMode = CodeMode::Wrap)
        @view = @editor.open_view(@editor.buffers.create("pager0", "", read_only: true, undo_enabled: false))
        add_commands
      end

      # Returns the unrendered content.
      def content : String
        @source
      end

      # Replaces the content with raw *text*. A cursor on the last line moves to the new last line, so the view
      # follows text that grows.
      def content=(text : String) : Nil
        tail = @plain.empty? || cursor.line.to_i >= @plain.size - 1
        relayout do
          @source = text
          @rendered = false
        end
        return unless tail && !@plain.empty?
        guard { select_only(TextEditUtil::Selection.new(TextEditUtil::Coord.new(@plain.size - 1))) }
        follow
      end

      # Shows *text* in the footer until the next key.
      def message=(text : String?) : Nil
        @message = text
      end

      # Returns whether the content is shown rendered.
      def rendered? : Bool
        @rendered
      end

      # Returns the line of the source, from 0, that the cursor is on. In a rendering it is exact at the start of a block
      # and estimated inside it.
      def source_line : Int32
        row = cursor.line.to_i
        line = (layout = @layout) ? layout.line_at(row) : @row_lines[row]? || 0
        line.clamp(0, Math.max(@source.count('\n'), 0))
      end

      # Moves the cursor to the row that shows *line* of the source, from 0.
      def goto_source(line : Int32) : Nil
        return if @plain.empty?
        row = source_row(line).clamp(0, @plain.size - 1)
        select_only(TextEditUtil::Selection.new(TextEditUtil::Coord.new(row)))
        follow
      end

      private def source_row(line : Int32) : Int32
        (layout = @layout) ? layout.row_at(line) : row_of(line + 1)
      end

      # Returns whether rows can be told apart by source line: always in the raw view, in a rendering only with anchors.
      private def located? : Bool
        return false if @plain.empty?
        (layout = @layout) ? !layout.anchors.empty? : true
      end

      # Returns the content line of the main cursor, from 0.
      def content_line : Int32
        @row_lines[cursor.line.to_i]? || 0
      end

      # Moves the cursor to the start of content line *line*, from 0, and brings it into view.
      def goto_content(line : Int32) : Nil
        return if @plain.empty?
        guard { select_only(TextEditUtil::Selection.new(TextEditUtil::Coord.new(row_of(line + 1)))) }
        follow
      end

      # Scrolls the end of content line *line* into view without moving the cursor or selections.
      def reveal_content(line : Int32) : Nil
        return if @plain.empty?
        row = last_row_of(line.clamp(0, @plain.size - 1))
        @top = (@screen_of_line[row] - page + 1).clamp(0, max_top)
      end

      # Selects the content lines *lines*, from 0, without the last line break.
      def select_content(lines : Range(Int32, Int32)) : Nil
        return if @plain.empty?
        first = row_of(lines.begin + 1)
        last = Math.max(last_row_of(lines.end), first)
        text = @plain[last]
        column = text.empty? ? 0 : text.bytesize - text[-1].bytesize
        guard { select_only(TextEditUtil::Selection.new(TextEditUtil::Coord.new(first), TextEditUtil::Coord.new(last, column))) }
        follow
      end

      # Returns the content line row *y* of the pane shows, or nil for none.
      def content_line_at(y : Int32) : Int32?
        row = row_at(y) || return nil
        row.line >= 0 ? @row_lines[row.line]? : nil
      end

      # Returns the text of each selection, in buffer order.
      def selected : Array(String)
        @view.selections.contents
      end

      # Returns the text `y` copies: each selection's content lines, without the breaks wrapping added or the
      # indent of code blocks, joined by newlines.
      def copied : String
        @view.selections.join('\n') { |sel| content_of(sel) }
      end

      private def content_of(sel : TextEditUtil::Selection) : String
        min, max = sel.min, sel.max
        last = max.line.to_i
        # A selection that takes a row's line break takes the rows wrapping continues that line on.
        if max.column.to_i >= @plain[last].bytesize
          while @row_lines[last + 1]? == @row_lines[last]
            last += 1
          end
        end
        String.build do |io|
          (min.line.to_i..last).each do |line|
            plain = @plain[line]
            from = line == min.line.to_i ? min.column.to_i : 0
            from = Math.max(from, Ansi.byte_at(plain, @line_prefix[line])) if @line_prefix[line] > 0
            to = line == max.line.to_i && line == last ? max.column.to_i + char_size(plain, max.column.to_i) : plain.bytesize + 1
            stop = Math.min(to, plain.bytesize)
            io << plain.byte_slice(from, stop - from) if stop > from
            io << '\n' if to > plain.bytesize && @row_lines[line + 1]? != @row_lines[line]
          end
        end
      end

      private def char_size(line : String, byte : Int32) : Int32
        cluster(line, byte).try(&.bytesize) || 1
      end

      # Returns the character at byte *byte* of *line* with what combines with it, or nil past the end.
      private def cluster(line : String, byte : Int32) : String?
        line.byte_slice(byte).each_grapheme.first.to_s if byte < line.bytesize
      end

      def update(msg : TUI::Msg) : TUI::Cmd?
        case msg
        when TUI::ResizeMsg
          @term_width, @term_height = msg.width, msg.height
          relayout { }
          nil
        when TUI::KeyMsg
          handle_key(msg)
        when TUI::MouseMsg
          return handle_mouse(msg) unless covered?
          @grabbed = nil
          stop_selecting
        when TUI::EdgeScroll::TickMsg
          return @edge.update(msg) { |rows| drag_past_edge(rows) } unless covered?
          stop_selecting
        else
          @input.update(msg)
        end
      end

      # Hides the cursors while another pane has the focus; selections stay shown.
      def focused=(value : Bool) : Nil
        @focused = value
      end

      def view : String
        @viewport.content = visible_rows.join('\n')
        base = draw_scrollbar(@viewport.render) + "\n" + footer
        return base unless @help_pane.open?
        # The commands go below the keys, full width, so their long usages leave the key columns packed.
        @help_pane.view(base, help_sections, [{"Commands (:)", @commands.help_rows}], @term_width, @term_height)
      end

      def pointer_shape(x : Int32, y : Int32) : VTUtil::PointerShape
        return VTUtil::PointerShape::Default if covered? || on_scrollbar?(x, y)
        row = row_at(y)
        row && row.line >= 0 ? VTUtil::PointerShape::Text : VTUtil::PointerShape::Default
      end

      # Returns the terminal's cursor in the open prompt, or `nil`.
      def text_cursor : TUIUtil::TextCursor?
        return if @prompt.nil? || @help_pane.open?
        @input.text_cursor.try(&.offset(1, @term_height - 1))
      end

      private def footer : String
        if prompt = @prompt
          line = " " + @input.view
          return line unless prompt.is_a?(Command)
          hint = Style.new.faint.render(@commands.hint(@input.value))
          return Ansi.truncate(line + "   " + hint, Math.max(@term_width, 0))
        end
        if message = @message
          return " " + @match_style.render(message)
        end
        if override = @footer_override
          text = override.call
          return text if text
        end
        hint = @count > 0 ? " #{@count}" : ""
        hint = " #{@pending_count > 0 ? @pending_count : ""}…" if @pending
        @help.short_view(@footer_keys) + hint
      end

      # Returns the keys the help pane lists, with the wrap, view and code states.
      private def help_sections : Array(HelpPane::Section)
        own = SECTIONS.map do |(title, entries)|
          {title, entries.reject(&.label.empty?).map { |e| {e.label, help_text(e)} }}
        end
        own + @extra_help
      end

      private def help_text(entry : Entry) : String
        case entry.effect
        when Command::Wrap     then "#{entry.help} (#{@soft_wrap ? "on" : "off"})"
        when Command::Raw      then "#{entry.help} (#{@rendered ? "rendered" : "raw"})"
        when Command::CodeMode then "#{entry.help} (#{@code_mode.to_s.downcase})"
        else                        entry.help
        end
      end

      private def handle_key(msg : TUI::KeyMsg) : TUI::Cmd?
        if @help_pane.open?
          return TUI::INTERRUPT if ABORT === msg
          @help_pane.update(msg, @term_height)
          return nil
        end
        return handle_prompt(msg) if @prompt
        @message = nil
        key = msg.key
        if pending = @pending
          @pending = nil
          c = key.char?
          return c ? finish_pending(pending, @pending_count, c) : nil
        end
        if (c = key.char?) && c.ascii_number? && (@count > 0 || c != '0')
          @count = @count * 10 + c.to_i
          return nil
        end
        count, @count = @count, 0
        if extra = @extra_keys[key.to_s]?
          return extra.call(count)
        end
        effect = KEYS[key.to_s]? || return nil
        case effect
        in Command
          command(effect, count)
        in TextEditUtil::Keys::Ask
          ask(effect, count)
          nil
        in TextEditUtil::Keys::CharAct
          wait(effect, count)
        in TextEditUtil::Keys::Act
          run(effect.call(count))
          nil
        end
      end

      private def wait(effect : TextEditUtil::Keys::CharAct | TextEditUtil::Keys::Ask | Command, count : Int32) : Nil
        @pending = effect
        @pending_count = count
      end

      private def finish_pending(pending : TextEditUtil::Keys::CharAct | TextEditUtil::Keys::Ask | Command, count : Int32, c : Char) : TUI::Cmd?
        case pending
        in Command
          view_motion(TextEditUtil::Keys::VIEW[c]? || return nil)
        in TextEditUtil::Keys::Ask
          TextEditUtil::Keys::GOTO[c]?.try { |target| run(TextEditUtil::Actions::Goto.new(target, pending.goto_extend?)) }
        in TextEditUtil::Keys::CharAct
          inner = pending == KEYS["alt+i"]?
          if (object = @extra_objects[c]?) && (inner || pending == KEYS["alt+a"]?)
            object.call(inner).try { |lines| select_content(lines) }
            return nil
          end
          pending.call(count, c).try { |action| run(action) }
        end
        nil
      end

      private def command(cmd : Command, count : Int32) : TUI::Cmd?
        case cmd
        when .quit?  then return TUI::QUIT
        when .abort? then return TUI::INTERRUPT
        when .help?  then @help_pane.open
        when .wrap?  then relayout { @soft_wrap = !@soft_wrap }
        when .raw?   then relayout { @rendered = !@rendered }
        when .code_mode?
          relayout { @code_mode = @code_mode.succ }
          @message = "code blocks: #{@code_mode.to_s.downcase}"
        when .yank?      then return yank
        when .page_down? then scroll(page * Math.max(count, 1))
        when .page_up?   then scroll(-page * Math.max(count, 1))
        when .half_down? then scroll(page // 2 * Math.max(count, 1))
        when .half_up?   then scroll(-(page // 2) * Math.max(count, 1))
        when .line_down? then scroll(Math.max(count, 1))
        when .line_up?   then scroll(-Math.max(count, 1))
        when .view?      then wait(cmd, count)
        when .prompt?    then open_prompt(cmd, count)
        end
        nil
      end

      private def ask(ask : TextEditUtil::Keys::Ask, count : Int32) : Nil
        if !ask.jump?
          open_prompt(ask, count)
        elsif count > 0
          run(TextEditUtil::Actions::GotoLine.new(row_of(count), ask.goto_extend?))
        else
          wait(ask, count)
        end
      end

      private def open_prompt(cmd : TextEditUtil::Keys::Ask | Command, count : Int32) : Nil
        @input = Widgets::PromptInput.new(Widgets::Cursor.new(terminal: terminal_cursor?))
        @input.prompt = cmd.is_a?(TextEditUtil::Keys::Ask) ? cmd.label : ":"
        @input.prompt_style = Style.new.foreground("240")
        @input.focus
        @prompt = cmd
        @prompt_count = count
      end

      private def handle_prompt(msg : TUI::KeyMsg) : TUI::Cmd?
        case msg
        when CONFIRM
          cmd = @prompt
          @prompt = nil
          return finish_prompt(cmd, @input.value, @prompt_count) if cmd
        when CANCEL
          @prompt = nil
        when COMPLETE
          if @prompt.is_a?(Command)
            @input.value = @commands.complete(@input.value)
          end
        else
          return @input.update(msg)
        end
        nil
      end

      private def finish_prompt(cmd : TextEditUtil::Keys::Ask | Command, value : String, count : Int32) : TUI::Cmd?
        return execute(value) if cmd.is_a?(Command)
        guard { @view.run(cmd.action(value, count)) }
        follow
        nil
      end

      # Runs the command *line*, reporting what goes wrong in the footer.
      private def execute(line : String) : TUI::Cmd?
        @commands.run(line)
      rescue e : CommandError
        @message = e.message
        nil
      end

      # Adds the pager's own commands: `quit`, `wrap`, `raw`, `code`, `help`, and a line number to go to.
      private def add_commands : Nil
        @commands << CommandSpec.new("quit", "", "quit", ->(_args : Array(String)) : TUI::Cmd? { TUI::QUIT },
          aliases: %w(q))
        @commands << CommandSpec.new("wrap", "", "toggle soft wrapping", ->(_args : Array(String)) : TUI::Cmd? {
          command(Command::Wrap, 0)
        })
        @commands << CommandSpec.new("raw", "", "toggle the rendered view", ->(_args : Array(String)) : TUI::Cmd? {
          command(Command::Raw, 0)
        })
        modes = CodeMode.values.map(&.to_s.downcase)
        @commands << CommandSpec.new("code", "[#{modes.join('|')}]", "show code blocks so, or the next way",
          ->(args : Array(String)) : TUI::Cmd? {
            if arg = args.first?
              mode = CodeMode.parse?(arg) || raise CommandError.new("unknown code block mode: #{arg}")
              relayout { @code_mode = mode }
              @message = "code blocks: #{arg.downcase}"
              nil
            else
              command(Command::CodeMode, 0)
            end
          }, choices: modes)
        @commands << CommandSpec.new("help", "", "show every key and command", ->(_args : Array(String)) : TUI::Cmd? {
          command(Command::Help, 0)
        })
        @commands.fallback = ->(name : String, _args : Array(String)) : TUI::Cmd? {
          n = name.to_i? || raise CommandError.new("unknown command: #{name}")
          run(TextEditUtil::Actions::GotoLine.new(row_of(n)))
          nil
        }
      end

      private def yank : TUI::Cmd
        list = @view.selections
        text = copied
        @message = "copied #{list.size} selection#{list.size == 1 ? "" : "s"}"
        Widgets::Clipboard.copy_cmd(text)
      end

      # Runs *action* on the buffer, showing what goes wrong in the footer, and brings the cursor into view.
      private def run(action : TextEditUtil::Action) : Nil
        guard { @view.run(action) }
        follow
      end

      private def guard(&) : Nil
        yield
      rescue e : TextEditUtil::Keys::Failure
        @message = e.message
      end

      # Whether the help or a prompt takes the input.
      private def covered? : Bool
        @help_pane.open? || !@prompt.nil?
      end

      private def handle_mouse(msg : TUI::MouseMsg) : TUI::Cmd?
        return wheel(msg) if msg.wheel?
        return if drag_scrollbar(msg)

        row = msg.y - @viewport.style.frame_top
        if msg.press?
          return unless msg.button.left? && 0 <= row < page
          # Keys may have moved the selection since the last click.
          @selecting.place(@view.selections.main.anchor) if msg.shift?
          # A drag that starts in the first row stays there without scrolling.
          @edge.margin = row == 0 ? 0 : 1
        end

        result = @selecting.handle(msg, coord_in_view(msg.x, row)) { |coord, unit| unit_around(coord, unit) }
        case result
        in .ignored?
          # Over a box's border there is no text, but the drag goes on.
          drag_edge(msg, row) if msg.motion? && @selecting.dragging?
        in .started?
          show_selecting
          nil
        in .extended?
          show_selecting
          drag_edge(msg, row) if msg.motion?
        in .finished?, .clicked?
          @edge.stop
        end
      end

      # Returns the scroll state of the rows, or nil when no scrollbar shows.
      private def scroll_state : TUI::Scroll?
        return unless scrollbar? && @viewport.style.border_right_size > 0 && max_top > 0
        state = TUI::Scroll.new(@screen.size, page)
        state.to(@top)
        state
      end

      private def on_scrollbar?(x : Int32, y : Int32) : Bool
        x == @term_width - 1 && 0 <= y - @viewport.style.frame_top < page && !scroll_state.nil?
      end

      private def draw_scrollbar(frame : String) : String
        return frame if frame.empty? || !(state = scroll_state)
        start, length = state.thumb(page)
        thumb = Array.new(length, SCROLL_THUMB).join('\n')
        TUIUtil.overlay(frame, thumb, x: @term_width - 1, y: @viewport.style.frame_top + start)
      end

      # Moves the view for a press on the scrollbar and the drag that follows; returns false for other events. A press
      # beside the thumb brings its middle there.
      private def drag_scrollbar(msg : TUI::MouseMsg) : Bool
        row = msg.y - @viewport.style.frame_top
        if msg.press?
          return false unless msg.button.left? && on_scrollbar?(msg.x, msg.y) && (state = scroll_state)
          stop_selecting
          start, length = state.thumb(page)
          @grabbed = start <= row < start + length ? row - start : length // 2
        end
        return false unless grabbed = @grabbed
        if msg.release?
          @grabbed = nil
        elsif state = scroll_state
          scroll(state.offset_at(row - grabbed, page) - @top)
        end
        true
      end

      private def wheel(msg : TUI::MouseMsg) : Nil
        columns, lines = msg.wheel_steps
        row = row_at(msg.y)
        return scroll_sideways(columns * @viewport.horizontal_step, row) if columns != 0
        delta = lines * @viewport.wheel_delta
        scroll(delta) unless row && row.fold >= 0 && scroll_fold(row.fold, delta)
      end

      # The margin counts at the top only, where the view can touch the edge of the screen.
      private def drag_edge(msg : TUI::MouseMsg, row : Int32) : TUI::Cmd?
        @edge.drag(msg.at(msg.x, row), page + @edge.margin)
      end

      private def drag_past_edge(rows : Int32) : Nil
        @top = (@top + rows).clamp(0, max_top)
        return unless coord = coord_in_view(@edge.x, @edge.y)
        @selecting.drag_to(coord) { |position, unit| unit_around(position, unit) }
        show_selecting
      end

      private def show_selecting : Nil
        anchor, head = @selecting.anchor, @selecting.head
        return unless anchor && head
        guard { select_only(TextEditUtil::Selection.new(anchor, head)) }
        follow
      end

      private def stop_selecting : Nil
        @selecting.clear
        @edge.stop
      end

      # Returns the buffer position at terminal column *x* in the row of the view nearest to *row*.
      private def coord_in_view(x : Int32, row : Int32) : TextEditUtil::Coord?
        coord_at(x, row.clamp(0, page - 1) + @viewport.style.frame_top)
      end

      private def unit_around(coord : TextEditUtil::Coord, unit : TUI::TextSelection::Unit) : {TextEditUtil::Coord, TextEditUtil::Coord}
        line = coord.line.to_i
        if unit.word?
          first, last = Calamus.word_bounds(@plain[line], coord.column.to_i)
          return {TextEditUtil::Coord.new(line, first), TextEditUtil::Coord.new(line, last)}
        end
        content = @row_lines[line]
        bottom = last_row_of(content)
        text = @plain[bottom]
        column = text.empty? ? 0 : text.bytesize - text[-1].bytesize
        {TextEditUtil::Coord.new(row_of(content + 1)), TextEditUtil::Coord.new(bottom, column)}
      end

      # Returns the screen row at terminal row *y*.
      private def row_at(y : Int32) : ScreenRow?
        top = y - @viewport.style.frame_top
        return nil if top < 0 || top >= page
        @screen[@top + top]?
      end

      # Returns the buffer position at terminal cell *x*, *y*.
      private def coord_at(x : Int32, y : Int32) : TextEditUtil::Coord?
        row = row_at(y) || @screen.last? || return nil
        return nil if row.line < 0
        col = Math.max(x - @viewport.style.frame_left - gutter, 0)
        col = wide? ? col + @x : row.buffer_column(col)
        TextEditUtil::Coord.new(row.line, Ansi.byte_at(@plain[row.line], col))
      end

      # Scrolls the box of *fold* *n* rows, back when negative; returns false when it cannot go further.
      private def scroll_fold(fold : Int32, n : Int32) : Bool
        first, last = @fold_rows[fold]
        limit = Math.max(last - first + 1 - fold_box, 0)
        top = @fold_tops[fold].clamp(0, limit)
        moved = (top + n).clamp(0, limit)
        return false if moved == top
        @fold_tops[fold] = moved
        build_screen
        true
      end

      # Returns the last buffer line of content line *n*, counted from 0.
      private def last_row_of(n : Int32) : Int32
        (@row_lines.bsearch_index { |line| line > n } || @row_lines.size) - 1
      end

      # Returns the first buffer line of content line *n*, counted from 1.
      private def row_of(n : Int32) : Int32
        @row_lines.bsearch_index { |line| line >= n - 1 } || Math.max(@row_lines.size - 1, 0)
      end

      private def select_only(selection : TextEditUtil::Selection) : Nil
        @view.selections = TextEditUtil::SelectionList.new(@view.buffer, selection)
      end

      # The rows of text in view.
      private def page : Int32
        Math.max(@viewport.max_height, 1)
      end

      private def gutter : Int32
        @show_line_numbers ? GUTTER : 0
      end

      private def cols : Int32
        Math.max(@viewport.max_width - gutter, 1)
      end

      # Whether lines keep their width and the text scrolls sideways.
      private def wide? : Bool
        !@soft_wrap
      end

      private def max_top : Int32
        Math.max(@screen.size - page, 0)
      end

      # Scrolls *n* rows down, back when negative, and moves the cursor into view when it leaves.
      private def scroll(n : Int32) : Nil
        @top = (@top + n).clamp(0, max_top)
        row = @screen_of_line[cursor.line.to_i]? || 0
        target = if row < @top
                   @screen[@top, page].find(&.line.>=(0))
                 elsif row >= @top + page
                   @screen[@top, page].reverse.find(&.line.>=(0))
                 end
        if target
          guard { select_only(TextEditUtil::Selection.new(TextEditUtil::Coord.new(target.line))) }
          follow
        end
      end

      # Scrolls the code block in *row* sideways by *n* columns, or the whole text with wrapping off.
      private def scroll_sideways(n : Int32, row : ScreenRow?) : Nil
        if row && row.block >= 0
          @shifts[row.block] = (@shifts[row.block] + n).clamp(0, @blocks[row.block].max_x + 1)
          build_screen
        elsif wide?
          @x = (@x + n).clamp(0, Math.max(@longest - cols, 0))
        end
      end

      private def view_motion(motion : TextEditUtil::Keys::ViewMotion) : Nil
        row = @screen_of_line[cursor.line.to_i]? || 0
        case motion
        in .center? then @top = (row - page // 2).clamp(0, max_top)
        in .top?    then @top = row.clamp(0, max_top)
        in .bottom? then @top = (row - page + 1).clamp(0, max_top)
        in .down?   then scroll(1)
        in .up?     then scroll(-1)
        in .left?   then scroll_sideways(-@viewport.horizontal_step, @screen[row]?)
        in .right?  then scroll_sideways(@viewport.horizontal_step, @screen[row]?)
        end
      end

      private def cursor : TextEditUtil::Coord
        @view.selections.main.cursor
      end

      # Returns the columns the character at byte *byte* of *line* covers, 1 past its end.
      private def cell(line : String, byte : Int32) : Int32
        Math.max(cluster(line, byte).try { |text| Ansi.width(text) } || 1, 1)
      end

      # Scrolls the code block and the text so the main cursor is in view.
      private def follow : Nil
        return if @plain.empty?
        coord = cursor
        line = coord.line.to_i.clamp(0, @plain.size - 1)
        plain = @plain[line]
        col = Ansi.width_at(plain, coord.column.to_i)
        width = cell(plain, coord.column.to_i)
        block = @line_block[line]? || -1
        @shifts.fill { |i| i == block ? @shifts[i] : 0 } if @code_mode.cut?
        if block >= 0 && (code = @line_code[line])
          if col >= code.prefix_width
            c = col - code.prefix_width
            if @code_mode.cut?
              # Only as far as the cursor needs, clear of the `…` at the right edge.
              shift = c + width > code.room - 1 ? c + width - code.room + 1 : 0
            else
              shift = into_view(@shifts[block], c, width, code.room)
            end
            @shifts[block] = shift.clamp(0, @blocks[block].max_x + 1)
          end
          if @code_mode.box?
            first = @blocks[block].lines.first.row
            @tops[block] = into_view(@tops[block], line - first, 1, box_height)
          end
        end
        if (fold = @line_fold[line]? || -1) >= 0
          first, last = @fold_rows[fold]
          height = fold_box
          top = @fold_tops[fold].clamp(0, Math.max(last - first + 1 - height, 0))
          @fold_tops[fold] = into_view(top, line - first, 1, height)
        end
        build_screen
        @top = into_view(@top, @screen_of_line[line], 1, page).clamp(0, max_top)
        return unless wide?
        @x = into_view(@x, col, width, cols).clamp(0, Math.max(@longest + 1 - cols, 0))
      end

      # Returns *offset* moved as little as shows the *size* cells at *at* in *room* cells.
      private def into_view(offset : Int32, at : Int32, size : Int32, room : Int32) : Int32
        offset = at if at < offset
        offset = at + size - room if at + size > offset + room
        offset
      end

      # The most code rows a box shows.
      private def box_height : Int32
        Math.max(page // 2, 3)
      end

      # The most rows the box of a fold shows.
      private def fold_box : Int32
        @fold_height > 0 ? @fold_height : box_height
      end

      private def build_screen : Nil
        @screen.clear
        @screen_of_line = Array.new(@plain.size, -1)
        i = 0
        while i < @plain.size
          fold = @line_fold[i]? || -1
          if fold >= 0 && i == @fold_rows[fold][0]
            first, last = @fold_rows[fold]
            size = last - first + 1
            height = fold_box
            if size > height
              top = @fold_tops[fold] = @fold_tops[fold].clamp(0, size - height)
              frame = Style.new.faint.render("── #{top + 1}–#{top + height} of #{size} ──")
              @screen << ScreenRow.new(-1, 0, 0, 0, frame: frame, fold: fold)
              height.times { |k| add_row(i + top + k, fold) }
              i = last + 1
              next
            end
          end
          block = @line_block[i]
          if block >= 0 && @code_mode.box? && @blocks[block].lines.size > box_height
            lines = @blocks[block].lines
            height = box_height
            top = @tops[block] = @tops[block].clamp(0, lines.size - height)
            @screen << ScreenRow.new(-1, 0, 0, 0, block, frame(lines, top, height))
            height.times { |k| add_row(i + top + k) }
            i += lines.size
            next
          end
          add_row(i)
          i += 1
        end
      end

      private def add_row(line : Int32, fold : Int32 = -1) : Nil
        @screen_of_line[line] = @screen.size
        block = @line_block[line]
        @screen << if block >= 0 && (code = @line_code[line])
          # Cut mode scrolls only the cursor's line.
          shift = @code_mode.cut? && line != cursor.line.to_i ? 0 : @shifts[block]
          ScreenRow.new(line, code.prefix_width, shift, code.room, block)
        else
          ScreenRow.new(line, 0, 0, Int32::MAX, fold: fold)
        end
      end

      # Returns the row above a box: the block's indent and which of its *lines* show.
      private def frame(lines : Array(Markdown::CodeLine), top : Int32, height : Int32) : String
        indent = " " * lines.first.prefix_width
        indent + Style.new.faint.render("── #{top + 1}–#{top + height} of #{lines.size} ──")
      end

      private def visible_rows : Array(String)
        rows = @screen[@top, page]? || [] of ScreenRow
        lines = rows.map { |row| draw(row) }
        filler = @show_line_numbers ? @line_number_style.render("   ~ │ ") : ""
        (page - lines.size).times { lines << filler }
        lines
      end

      private def draw(row : ScreenRow) : String
        number = ""
        if @show_line_numbers
          line = row.line
          first = line >= 0 && (line == 0 || @row_lines[line - 1] != @row_lines[line])
          number = @line_number_style.render(first ? "#{(@row_lines[line] + 1).to_s.rjust(4)} │ " : "     │ ")
        end
        if frame = row.frame
          return number + frame
        end
        line = row.line
        text = @styled[line]
        text = if code = @line_code[line]
                 code_cells(row, code, text)
               elsif wide?
                 Ansi.cut(text, @x, @x + cols)
               else
                 Ansi.truncate(text, cols)
               end
        number + Pager.paint(text, paints(row)) + Ansi::RESET
      end

      # Returns the cells of the code line *code* that *row* shows: the prefix, then the code from the block's
      # shift, padded to the room and marked `…` where cut in `CodeMode::Cut`.
      private def code_cells(row : ScreenRow, code : Markdown::CodeLine, text : String) : String
        left = row.prefix + row.shift
        piece = Ansi.cut(text, left, left + row.room)
        used = Ansi.width(piece)
        piece += code.pad * (row.room - used) if used < row.room
        if @code_mode.cut?
          mark = code.pad.includes?(' ') ? code.pad.sub(' ', '…') : "…"
          piece = Ansi.truncate(piece, row.room - 1) + mark if code.width > row.shift + row.room
          piece = Ansi.truncate_left(piece, 1, mark) if row.shift > 0
        end
        Ansi.cut(text, 0, row.prefix) + piece
      end

      # Returns the selections and cursors on *row*, in the columns of the row.
      private def paints(row : ScreenRow) : Array(Paint)
        line = row.line
        plain = @plain[line]
        # 1 marks a selected column, 2 a cursor.
        marks = [] of Int8
        mark = ->(from : Int32, to : Int32, kind : Int8) do
          each_segment(row, from, to) do |a, b|
            marks.concat(Array(Int8).new(b - marks.size, 0_i8)) if marks.size < b
            (a...b).each { |c| marks[c] = kind if kind > marks[c] }
          end
        end
        @view.selections.each do |sel|
          min, max = sel.min, sel.max
          next if line < min.line.to_i || line > max.line.to_i
          next unless @focused || min != max
          from = min.line.to_i == line ? Ansi.width_at(plain, min.column.to_i) : 0
          to = if max.line.to_i == line
                 Ansi.width_at(plain, max.column.to_i) + cell(plain, max.column.to_i)
               else
                 Ansi.width(plain) + 1
               end
          mark.call(from, to, 1_i8)
          c = sel.cursor
          if @focused && c.line.to_i == line
            at = Ansi.width_at(plain, c.column.to_i)
            mark.call(at, at + cell(plain, c.column.to_i), 2_i8)
          end
        end
        runs = [] of Paint
        start = 0
        marks.each_with_index do |kind, i|
          next if marks[i + 1]? == kind
          runs << Paint.new(start, i + 1, kind == 2 ? @match_highlight_style : @match_style) if kind > 0
          start = i + 1
        end
        runs
      end

      # Yields the stretches of the row's columns that columns *from* up to *to* of its buffer line show.
      private def each_segment(row : ScreenRow, from : Int32, to : Int32, & : Int32, Int32 ->) : Nil
        if row.block >= 0
          b = Math.min(to, row.prefix)
          yield from, b if b > from
          lo = row.prefix + row.shift
          a, b = Math.max(from, lo), Math.min(to, lo + row.room)
          yield a - row.shift, b - row.shift if b > a
        else
          x = wide? ? @x : 0
          a, b = Math.max(from - x, 0), Math.min(to - x, cols)
          yield a, b if b > a
        end
      end

      # Lays the content out again after the block, keeping the cursor on the same content line, or the same
      # source line, or its share of the text when the source lines are unknown, when the view changes between rendered and raw.
      private def relayout(& : ->) : Nil
        line = cursor.line.to_i
        size = @plain.size
        source = located? ? source_line : nil
        key = @row_lines[line]?
        basis = {@rendered, @rendered && @soft_wrap, @rendered ? cols : 0}
        # Where the selections and the top of the view are in the content, to put them back.
        spots = @view.selections.map { |sel| {spot(sel.anchor), spot(sel.cursor)} }
        main = @view.selections.main_index
        top_row = @screen[@top..]?.try(&.find(&.line.>=(0)))
        top_spot = top_row.try { |r| spot(TextEditUtil::Coord.new(r.line)) }
        top_gap = top_row ? (@screen_of_line[top_row.line]? || @top) - @top : 0
        yield
        return if @term_width == 0
        lay_out
        same = basis == {@rendered, @rendered && @soft_wrap, @rendered ? cols : 0}
        target = if key && same
                   row_of(key + 1)
                 elsif source && located?
                   source_row(source)
                 elsif size > 0
                   (line.to_f * @plain.size / size).round.to_i
                 else
                   0
                 end
        old = @view.buffer
        @view.buffer = new_buffer
        @editor.buffers.delete(old)
        target = target.clamp(0, Math.max(@plain.size - 1, 0))
        if same && !@plain.empty? && spots.all? { |(a, c)| a && c } && top_spot
          kept = spots.map { |(a, c)| TextEditUtil::Selection.new(place(a.not_nil!), place(c.not_nil!)) }
          guard { @view.selections = TextEditUtil::SelectionList.new(@view.buffer, kept, main_index: main.clamp(0, kept.size - 1)) }
          build_screen
          @top = ((@screen_of_line[place(top_spot).line.to_i]? || 0) - top_gap).clamp(0, max_top)
        else
          guard { select_only(TextEditUtil::Selection.new(TextEditUtil::Coord.new(target))) }
          @top = 0
          @x = 0
        end
        follow
      end

      # Returns *coord* as its content line, its row in that line and its byte column.
      private def spot(coord : TextEditUtil::Coord) : {Int32, Int32, Int32}?
        row = coord.line.to_i
        line = @row_lines[row]? || return nil
        {line, row - row_of(line + 1), coord.column.to_i}
      end

      # Returns the buffer position of *spot*, kept within the text the content line now has.
      private def place(spot : {Int32, Int32, Int32}) : TextEditUtil::Coord
        line, offset, column = spot
        first = row_of(line + 1)
        row = (first + offset).clamp(first, Math.max(last_row_of(line), first)).clamp(0, @plain.size - 1)
        text = @plain[row]
        column = column.clamp(0, text.bytesize)
        while column > 0 && column < text.bytesize && (text.byte_at(column) & 0xC0) == 0x80
          column -= 1
        end
        TextEditUtil::Coord.new(row, column)
      end

      private def new_buffer : TextEditUtil::Buffer
        @buffers += 1
        @editor.buffers.create("pager#{@buffers}", @plain.join('\n'), read_only: true, undo_enabled: false)
      end

      # Lays the content out for the screen: the rendering or the raw text, one row per buffer line.
      private def lay_out : Nil
        # A fold keeps its place in its box; one showing its last rows keeps showing them as it grows.
        kept = {} of Int32 => Int32
        @fold_rows.each_with_index do |(first, last), f|
          key = @row_lines[first]? || next
          top = @fold_tops[f]
          kept[key] = top >= last - first + 1 - fold_box ? Int32::MAX : top
        end
        @viewport.height = Math.max(@term_height - 1, 0)
        @viewport.width = @term_width
        @viewport.gutter = nil
        @viewport.horizontal = false
        @styled.clear
        @row_lines.clear
        @blocks = [] of Markdown::CodeBlock
        @layout = nil
        prefixes = [] of Int32
        # The text of rows a wrapped code line continues after: a space they end in is code, not padding.
        unpadded = {} of Int32 => String
        if @rendered
          fit = @soft_wrap ? @code_mode.fit : Markdown::CodeFit::Flow
          @layout = layout = @render.call(@soft_wrap ? cols : 0, fit)
          @styled.concat(layout.text.split('\n'))
          @blocks = layout.blocks if fit.keep?
          # Rows that continue a wrapped code line share its line, so modes and goto agree on line numbers.
          continued = Array.new(@styled.size, false)
          prefixes = Array.new(@styled.size, 0)
          layout.blocks.each do |block|
            block.lines.each do |code|
              rows = fit.wrap? && code.width > code.room ? (code.width + code.room - 1) // code.room : 1
              rows.times do |r|
                row = code.row + r
                next if row >= @styled.size
                prefixes[row] = code.prefix_width
                continued[row] = r > 0
                if r < rows - 1
                  unpadded[row] = Ansi.strip(code.prefix + Ansi.cut(code.code, r * code.room, (r + 1) * code.room))
                end
              end
            end
          end
          line = -1
          continued.each { |c| @row_lines << (c ? line : (line += 1)) }
        else
          @source.chomp.split('\n').each_with_index do |line, i|
            line = Ansi.expand_tabs(line)
            width = Ansi.width(line)
            if @soft_wrap && width > cols
              (0...width).step(cols).each do |left|
                @styled << Ansi.cut(line, left, left + cols)
                @row_lines << i
              end
            else
              @styled << line
              @row_lines << i
            end
          end
        end
        # A rendering pads its rows to the width, which selections should not take.
        @plain = @styled.map_with_index do |l, row|
          unpadded[row]? || (@rendered ? Ansi.strip(l).rstrip(' ') : Ansi.strip(l))
        end
        @longest = @plain.max_of? { |l| Ansi.width(l) } || 0
        @line_prefix = @rendered ? prefixes : Array.new(@styled.size, 0)
        @line_code = Array(Markdown::CodeLine?).new(@styled.size, nil)
        @line_block = Array.new(@styled.size, -1)
        @blocks.each_with_index do |block, b|
          block.lines.each do |code|
            @line_code[code.row] = code
            @line_block[code.row] = b
          end
        end
        @shifts = Array.new(@blocks.size, 0)
        @tops = Array.new(@blocks.size, 0)
        @line_fold = Array.new(@styled.size, -1)
        @fold_rows = [] of {Int32, Int32}
        @fold_tops = [] of Int32
        return if @rendered
        lines = @row_lines.last? || -1
        @folds.each do |fold|
          next if fold.begin > fold.end || fold.begin < 0 || fold.end > lines
          first, last = row_of(fold.begin + 1), last_row_of(fold.end)
          next if (first..last).any? { |l| @line_fold[l] >= 0 }
          (first..last).each { |l| @line_fold[l] = @fold_rows.size }
          @fold_rows << {first, last}
          @fold_tops << (kept[fold.begin]? || Int32::MAX)
        end
      end
    end
  end
end
