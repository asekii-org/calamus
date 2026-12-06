module Calamus
  # Raised when a buffer name is unknown or already taken.
  class BufferError < Exception
  end

  # Fired in a buffer after its editor started managing it.
  record BufferCreate, buffer : Buffer

  # Fired in a buffer after `BufferManager#open` bound it to a file that does
  # not exist yet.
  record BufferNewFile, buffer : Buffer

  # Fired in a buffer after `BufferManager#open` read it from its file.
  record BufferOpenFile, buffer : Buffer

  # Fired in a buffer after `BufferManager#delete` removed it and moved the
  # views showing it to other buffers.
  record BufferClose, buffer : Buffer

  class Buffer
    # Returns the name the buffer is listed under in its editor, or `nil`
    # when no editor manages it.
    getter name : String? = nil

    protected setter name : String?
  end

  # The buffers of an `Editor`, oldest first, each listed under a unique
  # name.
  #
  # ```
  # notes = editor.buffers.create("notes", "todo\n")
  # source = editor.buffers.open("src/main.cr")
  # editor.buffers["notes"] # => notes
  # editor.buffers.delete(notes)
  # ```
  class BufferManager
    include Indexable(Buffer)

    private SCRATCH = "*scratch*"

    @buffers = [] of Buffer
    @errors : Array(Exception)? = nil

    protected def initialize(@editor : Editor)
    end

    def size : Int32
      @buffers.size
    end

    # :nodoc:
    def unsafe_fetch(index : Int) : Buffer
      @buffers.unsafe_fetch(index)
    end

    # Returns the buffer named *name*, or bound to the file at path *name*.
    #
    # Raises `BufferError` when there is none.
    def [](name : String) : Buffer
      self[name]? || raise BufferError.new("no such buffer '#{name}'")
    end

    # Returns the buffer named *name*, or bound to the file at path *name*,
    # or `nil`.
    def []?(name : String) : Buffer?
      @buffers.find { |buffer| buffer.name == name } || begin
        path = Buffer.real_path(name)
        @buffers.find { |buffer| buffer.path == path }
      end
    end

    # Returns a new buffer named *name* and holding *text*, not bound to a
    # file, and fires `BufferCreate`.
    #
    # Raises `BufferError` when *name* is taken, and `HookError` after
    # creating the buffer when a handler raised.
    def create(name : String, text : String = "", *, read_only : Bool = false, undo_enabled : Bool = true) : Buffer
      raise BufferError.new("buffer name is already in use: '#{name}'") if self[name]?
      reporting do
        buffer = Buffer.new(text, read_only: read_only, undo_enabled: undo_enabled)
        register(buffer, name)
        buffer
      end
    end

    # Returns the buffer bound to the file at *path*, reading it when no
    # buffer is.
    #
    # A buffer read from an existing file fires `BufferCreate`, then
    # `BufferOpenFile`. When the file does not exist, the buffer is empty
    # and bound to *path*, and fires `BufferCreate`, then `BufferNewFile`.
    # A new buffer is named after the absolute path of the file. *read_only*
    # also makes an already open buffer read-only.
    #
    # Raises `BufferError` when the name is taken by a buffer bound to no or
    # another file, `File::Error` when the file cannot be read, and
    # `HookError` after opening when a handler raised.
    def open(path : Path | String, *, read_only : Bool = false) : Buffer
      real = Buffer.real_path(path)
      if buffer = @buffers.find { |candidate| candidate.path == real }
        buffer.read_only = true if read_only
        return buffer
      end
      raise BufferError.new("buffer name is already in use: '#{real}'") if @buffers.any? { |buffer| buffer.name == real }

      reporting do
        if File.exists?(real)
          buffer = Buffer.read(real, read_only: read_only)
          register(buffer, real)
          fire(buffer, BufferOpenFile.new(buffer))
        else
          buffer = Buffer.new("", read_only: read_only)
          buffer.path = real
          register(buffer, real)
          fire(buffer, BufferNewFile.new(buffer))
        end
        buffer
      end
    end

    # Lists *buffer* under *name* instead.
    #
    # Raises `ArgumentError` when the editor does not manage *buffer*, and
    # `BufferError` when another buffer has *name*.
    def rename(buffer : Buffer, name : String) : Nil
      check_managed(buffer)
      if @buffers.any? { |other| !other.same?(buffer) && other.name == name }
        raise BufferError.new("buffer name is already in use: '#{name}'")
      end
      buffer.name = name
    end

    # Stops managing *buffer* and fires `BufferClose` in it.
    #
    # Views showing *buffer* first move to the buffer they showed before it,
    # or to the newest buffer, creating an empty `*scratch*` buffer when
    # none is left. The buffer then has no `Buffer#name` and no parent.
    #
    # Raises `ArgumentError` when the editor does not manage *buffer*, and
    # `HookError` after the removal when a handler raised.
    def delete(buffer : Buffer) : Nil
      check_managed(buffer)
      reporting do
        @buffers.reject!(&.same?(buffer))
        @editor.forget(buffer)
        fire(buffer, BufferClose.new(buffer))
        buffer.name = nil
        buffer.parent = nil
      end
    end

    # Returns the buffer a view moves to when its buffer is deleted and it
    # showed no other.
    protected def fallback : Buffer
      @buffers.last? || create(SCRATCH)
    end

    private def check_managed(buffer : Buffer) : Nil
      return if buffer.parent.same?(@editor) && buffer.name
      raise ArgumentError.new("buffer is not managed by this editor")
    end

    private def register(buffer : Buffer, name : String) : Nil
      buffer.name = name
      buffer.parent = @editor
      @buffers << buffer
      fire(buffer, BufferCreate.new(buffer))
    end

    private def fire(buffer : Buffer, event) : Nil
      if errors = buffer.collect_hooks(event)
        @errors.try &.concat(errors)
      end
    end

    # Yields collecting handler errors, and raises them once the outermost
    # operation completed.
    private def reporting(& : -> U) : U forall U
      return yield if @errors
      errors = @errors = [] of Exception
      begin
        result = yield
      ensure
        @errors = nil
      end
      raise HookError.new(errors) unless errors.empty?
      result
    end
  end
end
