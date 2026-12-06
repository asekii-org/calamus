{% if flag?(:unix) %}
  lib LibC
    fun geteuid : UidT
  end
{% end %}

module Calamus
  # How `Buffer#save` writes over an existing file.
  enum WriteMethod
    # Truncates the file and writes into it, keeping its identity, links and
    # ownership.
    Overwrite
    # Writes a new file next to it and renames it over the original, so the
    # file is never seen half written.
    Replace
  end

  class Buffer
    # Returns the absolute path of the file the buffer reads and saves, or
    # `nil` when it is not bound to a file.
    getter path : String? = nil

    @file_status : FileStatus? = nil

    # The file state recorded when the buffer last read, saved or ignored
    # its file.
    private struct FileStatus
      getter modification_time : Time
      getter size : Int32
      getter digest : UInt32

      def initialize(@modification_time : Time, @size : Int32, @digest : UInt32)
      end
    end

    private BOM         = "\uFEFF"
    private BOM_BYTES   = BOM.to_slice
    private CRLF        = "\r\n"
    private LF          = 0x0A_u8
    private CR          = 0x0D_u8
    private OWNER_WRITE =   0o200
    private MODE_FLAGS  = {File::Flags::SetUser => 0o4000, File::Flags::SetGroup => 0o2000, File::Flags::Sticky => 0o1000}

    protected def initialize(@lines : Array(String), @read_only : Bool, @undo_enabled : Bool,
                             @eol_format : EolFormat, @bom : ByteOrderMark, @final_eol : FinalEol,
                             @path : String?, @file_status : FileStatus?)
      @changes = [Change.new(Change::Type::Insert, Coord.new, end_coord)]
    end

    # Returns a buffer holding *data* decoded as file contents.
    #
    # A leading UTF-8 byte order mark is removed and sets `#bom`.
    # `#eol_format` is `EolFormat::Crlf` when every line ends with `"\r\n"`,
    # which is then stored as `'\n'`. `#final_eol` records whether *data*
    # ends with a newline, and is `FinalEol::IfNotEmpty` for empty *data*.
    #
    # ```
    # buffer = Calamus::Buffer.decode("one\r\ntwo")
    # buffer[0]         # => "one\n"
    # buffer.eol_format # => Calamus::EolFormat::Crlf
    # buffer.final_eol  # => Calamus::FinalEol::Missing
    # buffer.encode     # => "one\r\ntwo"
    # ```
    def self.decode(data : Bytes | String, *, read_only : Bool = false, undo_enabled : Bool = true) : Buffer
      lines, bom, eol_format, final_eol = decode_lines(data.to_slice)
      new(lines, read_only, undo_enabled, eol_format, bom, final_eol, nil, nil)
    end

    # Returns a buffer holding the file at *path*, decoded like `.decode`
    # and bound to it.
    #
    # Raises `File::Error` when the file cannot be read.
    def self.read(path : Path | String, *, read_only : Bool = false, undo_enabled : Bool = true) : Buffer
      real = real_path(path)
      data, status = read_file(real)
      lines, bom, eol_format, final_eol = decode_lines(data)
      new(lines, read_only, undo_enabled, eol_format, bom, final_eol, real, status)
    end

    # Binds the buffer to the file at *path*, resolved to an absolute path,
    # or unbinds it with `nil`.
    #
    # The file need not exist. The buffer counts as never having read it,
    # so `#changed_on_disk?` is `true` whenever the file exists.
    def path=(path : Path | String | Nil) : Nil
      @path = path.try { |value| Buffer.real_path(value) }
      @file_status = nil
    end

    # Writes the buffer to *io* as file contents, with the byte order mark,
    # line endings and final newline that `#bom`, `#eol_format` and
    # `#final_eol` ask for.
    def encode(io : IO) : Nil
      eol = @eol_format.crlf? ? CRLF : EOL
      final_newline = @final_eol.present? ||
                      (@final_eol.if_not_empty? && (@lines.size != 1 || @lines[0] != EOL))
      io << BOM if @bom.utf8?
      last = @lines.size - 1
      @lines.each_with_index do |line, index|
        io.write(line.to_slice[0, line.bytesize - 1])
        io << eol if final_newline || index != last
      end
    end

    # Returns the buffer's file contents, as written by `#encode(io)`.
    def encode : String
      String.build { |io| encode(io) }
    end

    # Writes the buffer, encoded like `#encode`, to the file at *path*, or
    # to `#path` when *path* is `nil`.
    #
    # Saving to the buffer's own file marks the buffer as saved. Saving
    # elsewhere neither marks it nor binds it to the new file, and refuses
    # to write over an existing file unless *force* is set. *force* also
    # writes a file that lacks write permission, restoring its permissions
    # afterwards. *method* chooses how an existing regular file is written;
    # *sync* returns only once the data reached the disk.
    #
    # Raises `ArgumentError` when *path* is `nil` and the buffer has no
    # `#path`, `ReadOnlyError` when saving a read-only buffer to its own file,
    # `File::AlreadyExistsError` when *path* is another existing file and
    # *force* is not set, and `File::Error` when writing fails.
    def save(path : Path | String | Nil = nil, *, method : WriteMethod = WriteMethod::Overwrite,
             force : Bool = false, sync : Bool = false) : Nil
      target = path ? Buffer.real_path(path) : @path
      raise ArgumentError.new("cannot save a buffer without a path") unless target
      own_file = target == @path
      raise ReadOnlyError.new("cannot overwrite the file of a read-only buffer") if @read_only && own_file
      if !own_file && !force && File.file?(target)
        raise File::AlreadyExistsError.new("cannot overwrite an existing file without force", file: target)
      end

      write_file(target, method, force, sync)
      return unless own_file
      notify_saved
      @file_status = Buffer.read_file(target)[1]
    end

    # Replaces the text with the file at `#path`, decoded like `.decode`, and
    # marks the result as saved.
    #
    # With undo enabled the change is a minimal line diff that undoes as one
    # state; otherwise the history is cleared. Raises `ArgumentError` when
    # the buffer has no `#path` and `File::Error` when the file cannot be
    # read.
    def reload : Nil
      path = @path || raise ArgumentError.new("cannot reload a buffer without a path")
      data, status = Buffer.read_file(path)
      lines, bom, eol_format, final_eol = Buffer.decode_lines(data)
      reload_lines(lines, bom, eol_format, final_eol)
      @file_status = status
    end

    # Returns `true` if the file at `#path` changed since the buffer last
    # read, saved or ignored it, or exists although the buffer never read it.
    #
    # Returns `false` when the buffer has no `#path` or the file does not
    # exist. A file whose modification time changed but whose contents did
    # not counts as unchanged. Raises `File::Error` when the file exists but
    # cannot be read.
    def changed_on_disk? : Bool
      path = @path || return false
      info = File.info?(path) || return false
      status = @file_status
      return false if status && status.modification_time == info.modification_time
      current = Buffer.read_file(path)[1]
      !(status && status.size == current.size && status.digest == current.digest)
    end

    # Records the current state of the file at `#path`, so that
    # `#changed_on_disk?` is `false` until the file changes again.
    #
    # Use it to keep the buffer's text after the file changed. Raises
    # `ArgumentError` when the buffer has no `#path` and `File::Error` when
    # the file cannot be read.
    def ignore_disk_changes : Nil
      path = @path || raise ArgumentError.new("cannot check a buffer without a path")
      @file_status = Buffer.read_file(path)[1]
    end

    protected def self.decode_lines(data : Bytes) : {Array(String), ByteOrderMark, EolFormat, FinalEol}
      start = 0
      bom = ByteOrderMark::None
      if data.size >= BOM_BYTES.size && data[0, BOM_BYTES.size] == BOM_BYTES
        bom = ByteOrderMark::Utf8
        start = BOM_BYTES.size
      end

      crlf = lf = false
      line_count = 1
      position = start
      while newline = data.index(LF, position)
        if newline != start && data[newline - 1] == CR
          crlf = true
        else
          lf = true
        end
        line_count += 1
        position = newline + 1
      end

      eol_format = crlf && !lf ? EolFormat::Crlf : EolFormat::Lf
      final_eol = if start == data.size
                    FinalEol::IfNotEmpty
                  elsif data[-1] == LF
                    FinalEol::Present
                  else
                    FinalEol::Missing
                  end
      {split_data(data, start, eol_format.crlf?, line_count), bom, eol_format, final_eol}
    end

    private def self.split_data(data : Bytes, start : Int32, crlf : Bool, line_count : Int32) : Array(String)
      lines = Array(String).new(line_count)
      position = start
      while position < data.size
        newline = data.index(LF, position) || data.size
        length = newline - position
        length -= 1 if crlf && newline != data.size
        lines << line_of(data[position, length])
        position = newline + 1
      end
      lines << EOL if lines.empty?
      lines
    end

    private def self.line_of(text : Bytes) : String
      String.new(text.size + 1) do |buffer|
        buffer.copy_from(text.to_unsafe, text.size)
        buffer[text.size] = LF
        {text.size + 1, 0}
      end
    end

    protected def self.read_file(path : String) : {Bytes, FileStatus}
      File.open(path) do |file|
        info = file.info
        if info.directory?
          raise File::Error.from_os_error("Unable to read", Errno.new(LibC::EISDIR), file: path)
        end
        data = file.getb_to_end
        {data, FileStatus.new(info.modification_time, data.size, Murmur3.digest(data))}
      end
    end

    # Resolves the existing part of *path* like realpath(3) and appends the
    # missing rest, so files that do not exist yet get a stable name.
    protected def self.real_path(path : Path | String) : String
      expanded = Path[path].expand
      existing = expanded
      missing = [] of String
      loop do
        begin
          resolved = Path[File.realpath(existing)]
          return missing.reverse_each.reduce(resolved) { |joined, part| joined / part }.to_s
        rescue File::Error
          parent = existing.parent
          return expanded.to_s if parent == existing
          missing << existing.basename
          existing = parent
        end
      end
    end

    private def write_file(path : String, method : WriteMethod, force : Bool, sync : Bool) : Nil
      info = File.info?(path) if method.replace? || force
      info = nil unless info.try(&.file?)
      force &&= !info.nil?
      mode = info ? Buffer.mode_of(info) : 0
      File.chmod(path, mode | OWNER_WRITE) if force
      begin
        if info && method.replace?
          replace_file(path, info, mode, sync)
        else
          File.open(path, "w") { |file| write_contents(file, sync) }
        end
      ensure
        File.chmod(path, mode) if force
      end
    end

    private def replace_file(path : String, info : File::Info, mode : Int32, sync : Bool) : Nil
      temp = File.tempfile(".#{File.basename(path)}", nil, dir: File.dirname(path))
      begin
        write_contents(temp, sync)
        temp.close
        File.chown(temp.path, info.owner_id.to_i, info.group_id.to_i) if Buffer.root?
        File.chmod(temp.path, mode)
        File.rename(temp.path, path)
      rescue ex
        temp.close unless temp.closed?
        File.delete?(temp.path)
        raise ex
      end
    end

    private def write_contents(file : File, sync : Bool) : Nil
      encode(file)
      file.fsync if sync
    end

    protected def self.mode_of(info : File::Info) : Int32
      MODE_FLAGS.sum(info.permissions.value.to_i32) { |flag, bits| info.flags.includes?(flag) ? bits : 0 }
    end

    protected def self.root? : Bool
      {% if flag?(:unix) %}
        LibC.geteuid == 0
      {% else %}
        false
      {% end %}
    end
  end
end
