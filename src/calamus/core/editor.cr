module Calamus
  # A headless editor: the top `Scope`, holding the buffers, the views
  # showing them and the registers they share.
  #
  # ```
  # editor = Calamus::Editor.new
  # editor[Calamus::Options::TABSTOP] = 4
  # editor.hooks.on(Calamus::BufferCreate) { |event| puts event.buffer.name }
  # view = editor.open_view(editor.buffers.create("notes"))
  # ```
  class Editor < Scope
    # Returns the buffers of the editor.
    getter buffers : BufferManager { BufferManager.new(self) }

    # Returns the registers the views share.
    getter registers : Registers { Registers.new(self) }

    # Returns the recorded macros by register name, `'@'` or a lowercase
    # letter.
    getter macros : Hash(Char, Array(Action)) = {} of Char => Array(Action)

    @views = [] of View
    @word_dbs = {} of Buffer => WordDB

    # Returns the open views, oldest first.
    #
    # The view is read-only and must not be kept across `#open_view` or
    # `#close_view`.
    def views : ArrayView(View)
      ArrayView.new(@views)
    end

    # Returns a new view showing *buffer* with a single selection at its
    # start.
    #
    # Raises `ArgumentError` when the editor does not manage *buffer*.
    def open_view(buffer : Buffer) : View
      unless buffer.parent.same?(self) && buffer.name
        raise ArgumentError.new("buffer is not managed by this editor")
      end
      view = View.new(self, buffer)
      @views << view
      view
    end

    # Closes *view*; deleting buffers no longer moves it.
    def close_view(view : View) : Nil
      @views.reject!(&.same?(view))
    end

    # Returns the word database of *buffer*, with the buffer's
    # `Options::EXTRA_WORD_CHARS`.
    protected def word_db(buffer : Buffer) : WordDB
      chars = buffer[Options::EXTRA_WORD_CHARS]
      db = @word_dbs[buffer] ||= WordDB.new(buffer, chars)
      db.extra_word_chars = chars unless db.extra_word_chars.equals?(chars) { |a, b| a == b }
      db
    end

    protected def forget(buffer : Buffer) : Nil
      @word_dbs.delete(buffer)
      @views.each(&.forget(buffer))
    end
  end
end
