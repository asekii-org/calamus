require "texteditutil"
require "texteditutil/syntax"
require "./pager"
require "./widgets/editor"
require "./widgets/help"
require "./widgets/help_pane"
require "./widgets/prompt_input"

module Calamus
  # The editor program: open buffers, each shown raw and editable or as a rendered document.
  #
  # ```
  # app = Calamus::App.new(Path["/home/me/notes"])
  # app.open("todo.md")
  # Calamus::TUI::Program.new(app, alt_screen: true, mouse: true, drops: true, colors: true).run
  # ```
  class App < TUI::Model
    alias Buffer = TextEditUtil::Buffer

    private FILE_LIST  = "text/uri-list"
    private TEXT_TYPES = {"text/plain;charset=utf-8", "text/plain"}

    alias CommandSpec = Pager::CommandSpec

    SAVE   = Widgets::Binding.new(%w(ctrl+s), "ctrl+s", "save")
    QUIT   = Widgets::Binding.new(%w(ctrl+q), "ctrl+q", "quit")
    ABORT  = Widgets::Binding.new(%w(ctrl+c), "ctrl+c", "quit with an error status")
    KEYS   = Widgets::Binding.new(%w(f1), "f1", "keys")
    TOGGLE = Widgets::Binding.new(%w(alt+r), "alt+r", "rendered/raw")
    PROMPT = Widgets::Binding.new(%w(:), ":", "command")

    BINDINGS = [SAVE, QUIT, ABORT, KEYS, TOGGLE, PROMPT]

    SAVE_CHANGES = Widgets::Binding.new(%w(s y ctrl+s), "s", "save")
    DISCARD      = Widgets::Binding.new(%w(d n), "d", "discard")
    OVERWRITE    = Widgets::Binding.new(%w(o), "o", "overwrite")
    RELOAD       = Widgets::Binding.new(%w(r), "r", "reload")
    CANCEL       = Widgets::Binding.new(%w(esc), "esc", "cancel")

    PROMPT_STYLE = Style.new.foreground("212").inline
    ERROR_STYLE  = Style.new.foreground("203").inline

    # The theme that stands for `dark` or `light`, whichever fits the terminal.
    AUTO_THEME = "auto"

    # Extensions of files that have a rendered view whatever their text looks like.
    DOCUMENT_EXTENSIONS = %w(.md .markdown .mdown .mkd .rst .adoc .asciidoc .man .1 .2 .3 .4 .5 .6 .7 .8)

    private enum Question
      Unsaved
      Changed
    end

    # What the program remembers about a buffer beside its text.
    private class Document
      getter buffer : Buffer
      property? rendered = false
      property pager : Pager::Model? = nil
      property stamp = -1
      # The source line the rendered view was opened at, to notice whether it was scrolled.
      property entered = -1

      def initialize(@buffer : Buffer)
      end
    end

    # Returns the editor widget of the raw view.
    getter editor : Widgets::Editor

    # Returns the commands of the `:` line.
    getter commands = Pager::CommandTable.new

    # Returns the theme of both views: with `AUTO_THEME`, the one in use.
    getter theme : String

    # Whether the theme follows the terminal, and whether that is dark, as it is taken to be until it tells.
    @auto : Bool
    @dark = true

    @documents = {} of Buffer => Document
    # Line numbers as `set numbers` chose them; until then only the raw view has them.
    @numbers : Bool? = nil
    @bindings = {} of String => String
    @help_pane = HelpPane.new
    @help = Widgets::Help.new
    @command_line : Widgets::PromptInput? = nil
    @question : Question? = nil
    @leaving : TUI::Cmd? = nil
    @discarded = [] of Buffer
    @error : String? = nil
    @notice : String? = nil
    @width = 80
    @height = 24
    @quitting = false
    @drop : {Int32, Int32}?
    # The window title the terminal shows.
    @title : String? = nil

    # Returns a program without files. Relative paths are resolved against *directory* and a leading `~` against
    # *home*. With *paging*, documents open rendered and `q` quits while nothing is modified. `AUTO_THEME` needs a
    # program with `colors: true`, else it stays dark.
    def initialize(@directory : Path, *, @home : Path? = nil, theme : String = AUTO_THEME, @paging : Bool = false)
      @auto = theme == AUTO_THEME
      @theme = @auto ? "dark" : theme
      Markdown.styles(@theme)
      @documents.compare_by_identity
      @core = TextEditUtil::Editor.new
      @core.syntax_index.roots = [@directory.to_s]
      @scratch = scratch = @core.buffers.create("*scratch*")
      @editor = Widgets::Editor.new(@core.open_view(scratch), theme: @theme)
      @editor.cursor.terminal = true
      add_commands
    end

    # Opens the file at *path*, or an empty buffer that `:w` writes there, and moves to *line* and *column*, counted
    # from 1. Raises `IO::Error` or `TextEditUtil::BufferError` when it cannot be read.
    def open(path : String, line : Int32? = nil, column : Int32 = 1) : Nil
      full = resolve(path)
      raise File::Error.new("Is a directory", file: full) if File.directory?(full)
      if full.ends_with?(".gz") && File.exists?(full)
        text = Pager.file(full) || raise File::Error.new("Unable to read file", file: full)
        buffer = @core.buffers[full]? || @core.buffers.create(full, text, read_only: true)
      else
        buffer = @core.buffers.open(full)
      end
      show(buffer)
      line.try { |number| goto(number - 1, column - 1) }
    end

    # Opens *text* in a buffer called *name* that has no file yet.
    def open_text(text : String, name : String = "*stdin*") : Nil
      show(@core.buffers.create(name, text))
    end

    # Runs the commands in *text*, one per line; blank lines and lines starting with `#` are skipped. Raises
    # `Calamus::Error` naming the line that failed.
    def configure(text : String) : Nil
      text.each_line.with_index(1) do |line, number|
        line = line.strip
        next if line.empty? || line.starts_with?('#')
        begin
          @commands.run(line)
        rescue error : Pager::CommandError | Error
          raise Error.new("line #{number}: #{error.message}")
        end
      end
    end

    # Returns the buffer on screen.
    def buffer : Buffer
      @editor.session.buffer
    end

    # Returns whether the rendered view is on screen.
    def rendered? : Bool
      document.rendered?
    end

    # Switches between the raw and the rendered view, staying at the same place in the text.
    def toggle : Nil
      rendered? ? show_raw : show_rendered
    end

    def init : TUI::Cmd?
      TUI.batch(@editor.focus, retitle)
    end

    def update(msg : TUI::Msg) : TUI::Cmd?
      cmd = case msg
            when TUI::ResizeMsg
              @width, @height = msg.width, msg.height
              pager.try(&.update(msg))
              nil
            when TUI::KeyMsg
              key(msg)
            when TUI::MouseMsg, TUI::PasteMsg
              if line = @command_line
                msg.is_a?(TUI::PasteMsg) ? line.update(msg) : nil
              elsif @question || @help_pane.open?
                nil
              else
                forward(msg)
              end
            when TUI::ColorsMsg
              @dark = msg.dark?
              self.theme = AUTO_THEME if @auto
              nil
            when TUI::DragMsg
              drag(msg)
            when TUI::DropDataMsg
              dropped(msg)
            else
              @command_line.try(&.update(msg))
              forward(msg)
            end
      fit
      # A command that ends the program has to reach it as it is.
      return cmd if @quitting
      title = retitle
      title ? TUI.batch(cmd, title) : cmd
    end

    # Returns the command that names the buffer on screen in the window title, or nil when it does already.
    private def retitle : TUI::Cmd?
      title = buffer.same?(@scratch) ? "calamus" : "#{label(buffer)} - calamus"
      return if title == @title
      @title = title
      TUIUtil.window_title(title)
    end

    def view : String
      return "" if @quitting
      if pager = self.pager
        return pager.view
      end
      base = @height < 2 ? footer : "#{@editor.view}\n#{footer}"
      return base unless @help_pane.open?
      @help_pane.view(base, sections, [] of HelpPane::Section, @width, @height)
    end

    def pointer_shape(x : Int32, y : Int32) : VTUtil::PointerShape
      return VTUtil::PointerShape::Default if @quitting || @question || @command_line || @help_pane.open?
      pager.try(&.pointer_shape(x, y)) || @editor.pointer_shape(x, y)
    end

    def text_cursor : TUIUtil::TextCursor?
      return if @quitting || @question || @help_pane.open?
      if line = @command_line
        return line.text_cursor.try(&.offset(0, @height - 1))
      end
      return pager.try(&.text_cursor) if rendered?
      @editor.text_cursor unless @height < 2
    end

    private def drag(msg : TUI::DragMsg) : TUI::Cmd?
      return if msg.left?
      mime = drop_type(msg)
      if msg.dropped?
        @error = @notice = nil
        return TUI::DragDrop.finish_cmd(nil) unless mime
        @drop = {msg.x, msg.y}
        TUI::DragDrop.read_cmd(mime)
      elsif mime
        TUI::DragDrop.accept_cmd([mime])
      else
        TUI::DragDrop.reject_cmd
      end
    end

    # The type to take from a drag: files anywhere, text only where it can be inserted.
    private def drop_type(msg : TUI::DragMsg) : String?
      return if @quitting || @question || @command_line || @help_pane.open?
      return FILE_LIST if msg.offers?(FILE_LIST)
      return if rendered? || buffer.read_only?
      TEXT_TYPES.find { |mime| msg.offers?(mime) }
    end

    private def dropped(msg : TUI::DropDataMsg) : TUI::Cmd?
      place, @drop = @drop, nil
      if error = msg.error
        @error = error.to_s
      elsif msg.mime == FILE_LIST
        return TUI::DragDrop.finish_cmd if open_dropped(msg.paths)
      elsif place && !rendered? && !buffer.read_only?
        return TUI.batch(@editor.drop(msg.text, *place), TUI::DragDrop.finish_cmd)
      end
      TUI::DragDrop.finish_cmd(nil)
    end

    # Opens the files at *paths*, shows the first and returns whether any opened.
    private def open_dropped(paths : Array(String)) : Bool
      @error = "no local files dropped" if paths.empty?
      opened = paths.select { |path| attempt { open(path) } }
      attempt { open(opened.first) } if opened.size > 1
      !opened.empty?
    end

    private def forward(msg : TUI::Msg) : TUI::Cmd?
      if pager = self.pager
        cmd = pager.update(msg)
        cmd && (cmd == TUI::QUIT || cmd == TUI::INTERRUPT) ? leave(cmd) : cmd
      else
        @editor.update(msg)
      end
    end

    private def key(msg : TUI::KeyMsg) : TUI::Cmd?
      @error = @notice = nil
      if question = @question
        return answer(question, msg)
      elsif @command_line
        return command_key(msg)
      elsif @help_pane.open? && !(ABORT === msg)
        @help_pane.update(msg, @height)
        return
      end
      case msg
      when SAVE   then save; return
      when QUIT   then return leave(TUI::QUIT)
      when ABORT  then return leave(TUI::INTERRUPT)
      when TOGGLE then attempt { toggle }; return
      end
      return forward(msg) if rendered?
      return @help_pane.open if KEYS === msg
      if @editor.idle?
        name = msg.to_s
        if command = @bindings[name]?
          return execute(command)
        elsif PROMPT === msg
          return prompt
        elsif name == "q" && @paging && !modified
          return leave(TUI::QUIT)
        end
      end
      @editor.update(msg)
    end

    private def document : Document
      @documents[buffer] ||= Document.new(buffer)
    end

    # Returns the rendered view when it is on screen, rebuilt when the text changed.
    private def pager : Pager::Model?
      doc = document
      return unless doc.rendered?
      stamp = doc.buffer.timestamp.to_i
      if (pager = doc.pager) && doc.stamp == stamp
        return pager
      end
      line = doc.pager.try(&.source_line)
      pager = build_pager(doc.buffer.to_s.scrub)
      line.try { |number| pager.goto_source(number) }
      doc.stamp = stamp
      doc.pager = pager
    end

    private def build_pager(text : String) : Pager::Model
      viewport = Widgets::Viewport.new(0, 0)
      viewport.style = Style.new.border(Border::ROUNDED).padding(0, 1)
      pager = Pager::Model.new(viewport, text, Pager.renderer(text, @theme),
        match_style: Style.new.foreground("212").bold,
        match_highlight_style: Style.new.foreground("235").background("225").bold,
        rendered: true,
        show_line_numbers: @numbers || false,
        line_number_style: Style.new.foreground("237"),
        soft_wrap: @editor.soft_wrap?)
      pager.extra_keys["i"] = ->(_count : Int32) { edit }
      pager.extra_keys[":"] = ->(_count : Int32) { prompt }
      @bindings.each { |name, command| pager.extra_keys[name] = ->(_count : Int32) { execute(command) } }
      pager.extra_help << {"File", help_entries([SAVE, QUIT, TOGGLE]) + [{"i", "edit here"}]}
      pager.extra_help << {"Commands", @commands.help_rows}
      pager.footer_keys = [Widgets::Binding.new(%w(i), "i", "edit"), TOGGLE, KEYS, Widgets::Binding.new(%w(q), "q", "quit")]
      pager.footer_override = -> { status }
      pager.terminal_cursor = true
      pager.scrollbar = true
      pager.update(TUI::ResizeMsg.new(@width, @height))
      pager
    end

    # Edits at the place the rendered view shows.
    private def edit : TUI::Cmd?
      show_raw
      if buffer.read_only?
        @error = "buffer is read-only"
        return
      end
      @editor.update(TUI::KeyMsg.new(TUI::Key.char('i')))
    end

    private def show_rendered : Nil
      doc = document
      return if doc.rendered?
      unless renderable?(doc.buffer)
        @error = "no rendered view: not a document"
        return
      end
      @editor.session.run(TextEditUtil::Actions::ExitInsert.new) if @editor.inserting?
      line = @editor.session.selections.main.cursor.line.to_i
      doc.rendered = true
      if pager = self.pager
        pager.goto_source(line)
        doc.entered = pager.source_line
      end
    end

    private def show_raw : Nil
      doc = document
      return unless pager = self.pager
      line = pager.source_line
      doc.rendered = false
      # An unscrolled view keeps the selections the raw view had.
      @editor.goto_line(line) unless line == doc.entered
    end

    private def renderable?(buffer : Buffer) : Bool
      name = label(buffer).rchop(".gz")
      DOCUMENT_EXTENSIONS.includes?(File.extname(name).downcase) || Markdown.document?(buffer.to_s)
    end

    private def show(buffer : Buffer) : Nil
      @editor.session.run(TextEditUtil::Actions::ExitInsert.new) if @editor.inserting?
      fresh = !@documents.has_key?(buffer)
      @editor.session.buffer = buffer unless buffer.same?(self.buffer)
      show_rendered if fresh && @paging && renderable?(buffer)
      drop_scratch
    end

    # Drops the unused buffer the program starts with once there is another one.
    private def drop_scratch : Nil
      return unless scratch = @scratch
      return if scratch.same?(buffer)
      @core.buffers.delete(scratch) unless scratch.modified?
      @documents.delete(scratch)
      @scratch = nil
    end

    private def goto(line : Int32, column : Int32 = 0) : Nil
      @editor.goto_line(line, column)
      if pager = self.pager
        pager.goto_source(line)
        document.entered = pager.source_line
      end
    end

    private def resolve(path : String) : String
      if (home = @home) && (path == "~" || path.starts_with?("~/"))
        path = home.join(path.lchop('~').lchop('/')).to_s
      end
      Path[path].expand(@directory).to_s
    end

    # Commands

    private def add_commands : Nil
      add "write", "[PATH]", "save, or save as PATH", %w(w), raw: true { |args| save(args.first?); nil }
      add "write!", "[PATH]", "save, replacing what is there", %w(w!), raw: true { |args| save(args.first?, force: true); nil }
      add "quit", "", "quit, asking about unsaved changes", %w(q) { leave(TUI::QUIT) }
      add "quit!", "", "quit without saving", %w(q!) { finish(TUI::QUIT) }
      add "write-quit", "", "save and quit", %w(wq x) { save ? leave(TUI::QUIT) : (@leaving = TUI::QUIT if @question; nil) }
      add "edit", "PATH", "open a file", %w(e), raw: true do |args|
        path = args.first? || raise Pager::CommandError.new("edit needs a path")
        attempt { open(path) }
        nil
      end
      add "buffer", "[NAME]", "show a buffer, or list them", %w(b), raw: true { |args| pick(args.first?); nil }
      add "buffer-next", "", "show the next buffer", %w(bn) { cycle(1); nil }
      add "buffer-previous", "", "show the previous buffer", %w(bp) { cycle(-1); nil }
      add "buffer-delete", "", "close the buffer", %w(bd) { close(false); nil }
      add "buffer-delete!", "", "close the buffer without saving", %w(bd!) { close(true); nil }
      add "toggle", "", "switch between rendered and raw view", %w(view) { toggle; nil }
      add "set", "OPTION VALUE", "set theme, wrap, numbers or tabstop", choices: %w(theme wrap numbers tabstop) do |args|
        set(args)
        nil
      end
      add "bind", "KEY COMMAND", "run COMMAND on KEY", raw: true { |args| bind(args); nil }
      @commands.fallback = ->(name : String, args : Array(String)) do
        if (number = name.to_i?) && args.empty?
          goto(Math.max(number, 1) - 1)
          nil.as(TUI::Cmd?)
        elsif pager = self.pager
          pager.commands.run(([name] + args).join(' '))
        else
          raise Pager::CommandError.new("unknown command: #{name}")
        end
      end
    end

    private def add(name : String, args : String, help : String, aliases = [] of String, *,
                    choices = [] of String, raw = false, &run : Array(String) -> TUI::Cmd?) : Nil
      @commands << CommandSpec.new(name, args, help, run, choices, aliases, raw)
    end

    private def set(args : Array(String)) : Nil
      raise Pager::CommandError.new("set needs an option and a value") unless args.size == 2
      name, value = args
      case name
      when "theme"   then self.theme = value
      when "wrap"    then @editor.soft_wrap = switch(value)
      when "numbers" then @editor.show_line_numbers = @numbers = switch(value)
      when "tabstop"
        columns = value.to_i?.try { |number| number if 1 <= number <= 32 }
        raise Pager::CommandError.new("tabstop must be from 1 to 32") unless columns
        @core[TextEditUtil::Options::TABSTOP] = columns
      else
        raise Pager::CommandError.new("unknown option: #{name}")
      end
      forget_pagers
    end

    private def switch(value : String) : Bool
      case value
      when "on", "true", "yes"  then true
      when "off", "false", "no" then false
      else                           raise Pager::CommandError.new("expected on or off, not #{value}")
      end
    end

    # Sets the theme of both views: a bundled name, the path of a YAML theme or `AUTO_THEME`. Raises `Calamus::Error`
    # when there is none.
    def theme=(theme : String) : String
      auto = theme == AUTO_THEME
      if auto
        theme = @dark ? "dark" : "light"
      elsif theme.includes?('/')
        theme = resolve(theme)
      end
      Markdown.styles(theme)
      @auto = auto
      return theme if theme == @theme
      @editor.theme = theme
      @theme = theme
      forget_pagers
      theme
    end

    private def bind(args : Array(String)) : Nil
      name, _, command = (args.first? || "").partition(' ')
      command = command.lstrip.lchop(':')
      raise Pager::CommandError.new("bind needs a key and a command") if command.empty?
      key = TUI::Key.parse(name) || raise Pager::CommandError.new("no key called #{name}")
      @bindings[key.to_s] = command
      forget_pagers
    end

    # Has every rendered view rebuilt when it is next shown, at the same place.
    private def forget_pagers : Nil
      @documents.each_value(&.stamp=(-1))
    end

    private def pick(name : String?) : Nil
      unless name
        names = @core.buffers.map do |buffer|
          "#{buffer.same?(self.buffer) ? "%" : ""}#{label(buffer)}#{buffer.modified? ? " [+]" : ""}"
        end
        @notice = names.join("  ")
        return
      end
      found = @core.buffers.find { |buffer| label(buffer) == name } ||
              @core.buffers.find { |buffer| label(buffer).includes?(name) }
      raise Pager::CommandError.new("no buffer called #{name}") unless found
      show(found)
    end

    private def cycle(step : Int32) : Nil
      index = @core.buffers.index! { |buffer| buffer.same?(self.buffer) }
      show(@core.buffers[(index + step) % @core.buffers.size])
    end

    private def close(force : Bool) : Nil
      closing = buffer
      raise Pager::CommandError.new("unsaved changes: use bd! to drop them") if closing.modified? && !force
      @editor.session.run(TextEditUtil::Actions::ExitInsert.new) if @editor.inserting?
      @core.buffers.delete(closing)
      @documents.delete(closing)
      @scratch = nil if closing.same?(@scratch)
    end

    # Returns the name of *buffer* as the user would type it.
    private def label(buffer : Buffer) : String
      (buffer.name || "*unnamed*").lchop("#{@directory}/")
    end

    private def prompt : TUI::Cmd?
      line = Widgets::PromptInput.new(Widgets::Cursor.new(terminal: true))
      line.prompt = ":"
      line.prompt_style = PROMPT_STYLE
      line.width = Math.max(@width - 1, 1)
      @command_line = line
      line.focus
    end

    private def command_key(msg : TUI::KeyMsg) : TUI::Cmd?
      return unless line = @command_line
      case msg.to_s
      when "ctrl+c", "esc"
        @command_line = nil
      when "enter"
        @command_line = nil
        return execute(line.value)
      when "tab"
        line.value = complete(line.value)
      when "backspace"
        return @command_line = nil if line.value.empty?
        return line.update(msg)
      else
        return line.update(msg)
      end
      nil
    end

    private def execute(line : String) : TUI::Cmd?
      return if line.blank?
      @commands.run(line)
    rescue error : Pager::CommandError | Error
      @error = error.message
      nil
    end

    private def complete(text : String) : String
      name, space, rest = text.partition(' ')
      return @commands.complete(text) if space.empty?
      candidates = case @commands[name].try(&.name)
                   when "buffer"                  then @core.buffers.map { |buffer| label(buffer) }
                   when "edit", "write", "write!" then paths(rest)
                   else                                return @commands.complete(text)
                   end
      matches = candidates.select(&.starts_with?(rest))
      return text if matches.empty?
      "#{name} #{matches.reduce { |common, match| shared(common, match) }}"
    end

    private def shared(left : String, right : String) : String
      size = 0
      left.each_char.zip(right.each_char).each do |one, other|
        break unless one == other
        size += 1
      end
      left[0, size]
    end

    private def paths(typed : String) : Array(String)
      folder = typed[0, (typed.rindex('/') || -1) + 1]
      full = resolve(folder.empty? ? "." : folder)
      Dir.children(full).sort!.map do |name|
        "#{folder}#{name}#{File.directory?(File.join(full, name)) ? "/" : ""}"
      end
    rescue IO::Error
      [] of String
    end

    # Saving and leaving

    # Returns whether the buffer was written; a question may be open when not.
    private def save(path : String? = nil, *, force : Bool = false) : Bool
      return save_as(resolve(path), force) if path
      unless buffer.path
        @error = "no file name: use :w PATH"
        return false
      end
      if !force && buffer.changed_on_disk?
        @question = Question::Changed
        return false
      end
      write(force)
    end

    private def write(force : Bool) : Bool
      attempt do
        buffer.save(force: force)
        @editor.mark_saved
        @notice = "saved #{label(buffer)}"
      end
    end

    # Writes to *path*. A buffer without a file is bound to it; a file's buffer keeps its own, so this makes a copy.
    private def save_as(path : String, force : Bool) : Bool
      return save(force: force) if path == buffer.path
      attempt do
        buffer.save(path, force: force)
        unless buffer.path || buffer.read_only?
          buffer.path = path
          buffer.ignore_disk_changes
          @core.buffers.rename(buffer, path)
          @editor.mark_saved
          @scratch = nil if buffer.same?(@scratch)
        end
        @notice = "saved #{path.lchop("#{@directory}/")}"
      end
    end

    private def attempt(&) : Bool
      yield
      true
    rescue File::AlreadyExistsError
      @error = "file exists: use :w! PATH to replace it"
      false
    rescue error : IO::Error | TextEditUtil::ReadOnlyError | TextEditUtil::BufferError | Error
      @error = Calamus.reason(error)
      false
    end

    # Returns a buffer whose changes would be lost.
    private def modified : Buffer?
      @core.buffers.find { |buffer| buffer.modified? && @discarded.none?(&.same?(buffer)) }
    end

    private def leave(cmd : TUI::Cmd) : TUI::Cmd?
      return finish(cmd) unless unsaved = modified
      show(unsaved)
      @leaving = cmd
      @question = Question::Unsaved
      nil
    end

    private def finish(cmd : TUI::Cmd) : TUI::Cmd?
      @quitting = true
      cmd
    end

    private def answer(question : Question, msg : TUI::KeyMsg) : TUI::Cmd?
      return finish(TUI::INTERRUPT) if ABORT === msg
      if CANCEL === msg
        @question = @leaving = nil
        @discarded.clear
        return
      end
      done = case question
             in .unsaved?
               if SAVE_CHANGES === msg
                 @question = nil
                 save
               elsif DISCARD === msg
                 @discarded << buffer
                 true
               else
                 return
               end
             in .changed?
               if OVERWRITE === msg
                 @question = nil
                 write(force: true)
               elsif RELOAD === msg
                 @question = nil
                 reload
               else
                 return
               end
             end
      # Saving may have asked its own question, which goes on leaving when answered.
      return if @question && !done
      @question = nil
      leaving, @leaving = @leaving, nil
      done && leaving ? leave(leaving) : nil
    end

    private def reload : Bool
      @editor.session.run(TextEditUtil::Actions::ExitInsert.new) if @editor.inserting?
      attempt do
        buffer.reload
        @editor.mark_saved
      end
    end

    # Drawing

    private def fit : Nil
      @editor.show_status = @height >= 3
      @editor.width = @width
      @editor.height = Math.max(@height - 1, 1)
      @help.width = @width
      @command_line.try(&.width=(Math.max(@width - 1, 1)))
    end

    private def footer : String
      status || begin
        name = "#{label(buffer)}#{buffer.read_only? ? " [read-only]" : ""}"
        keys = @help.short_view([PROMPT, SAVE, TOGGLE, KEYS, QUIT])
        Ansi.truncate("#{PROMPT_STYLE.render(name)}  #{keys}", @width, "…")
      end
    end

    # Returns the line that takes the place of the key hints, if there is something to say.
    private def status : String?
      if question = @question
        text, choices = case question
                        in .unsaved?
                          {"Save changes to #{label(buffer)}?", [SAVE_CHANGES, DISCARD, CANCEL]}
                        in .changed?
                          {"#{label(buffer)} changed on disk.", [OVERWRITE, RELOAD, CANCEL]}
                        end
        Ansi.truncate("#{PROMPT_STYLE.render(text)}  #{@help.short_view(choices)}", @width, "…")
      elsif line = @command_line
        line.view
      elsif error = @error
        Ansi.truncate(ERROR_STYLE.render(error), @width, "…")
      elsif notice = @notice
        Ansi.truncate(notice, @width, "…")
      end
    end

    private def help_entries(bindings : Array(Widgets::Binding)) : Array({String, String})
      bindings.map { |binding| {binding.help_key, binding.help_desc} }
    end

    private def sections : Array(HelpPane::Section)
      own = [{"File", help_entries(BINDINGS)}, {"Commands", @commands.help_rows}]
      own + @editor.keymap.sections.map do |section|
        entries = section.entries.reject do |entry|
          entry.label.empty? || entry.keys.all? { |key| BINDINGS.any?(&.keys.includes?(key)) }
        end
        {section.title, entries.map { |entry| {entry.label, entry.help} }}
      end
    end
  end
end
