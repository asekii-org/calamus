module Calamus
  # Raised when modifying a `Buffer` that is read-only.
  class ReadOnlyError < Exception
    def initialize(message : String = "buffer is read-only")
      super(message)
    end
  end

  # The line ending a buffer is written with.
  enum EolFormat
    Lf
    Crlf
  end

  # Whether a buffer is written with a byte order mark.
  enum ByteOrderMark
    None
    Utf8
  end

  # Whether a buffer is written with a newline after its last line.
  enum FinalEol
    Present
    Missing
    # Present unless the buffer is empty.
    IfNotEmpty
  end

  # A change to a buffer's text, as reported by `Buffer#changes_since`.
  #
  # An insertion covers the inserted text; an erasure covers the erased text
  # in the coordinates it had before the change.
  struct Change
    enum Type
      Insert
      Erase
    end

    getter type : Type
    getter begin : Coord
    getter end : Coord

    protected def initialize(@type : Type, @begin : Coord, @end : Coord)
    end

    def insert? : Bool
      @type.insert?
    end

    def erase? : Bool
      @type.erase?
    end
  end

  # An edit recorded in the undo history: *content* inserted or erased at
  # *coord*.
  struct Modification
    enum Type
      Insert
      Erase
    end

    getter type : Type
    getter coord : Coord
    getter content : String

    protected def initialize(@type : Type, @coord : Coord, @content : String)
    end

    # Returns the modification that reverts this one.
    def inverse : Modification
      Modification.new(@type.insert? ? Type::Erase : Type::Insert, @coord, @content)
    end
  end

  # Text stored as lines, with an undo tree and a log of changes.
  #
  # Every line ends with `'\n'` and a buffer always has at least one line.
  # Positions are `Coord` values: a line index and a byte offset into the
  # line. Ranges are `Range(Coord, Coord)`; an exclusive range ends before
  # its end coordinate, an inclusive one after the character at its end coordinate.
  #
  # ```
  # buffer = Calamus::Buffer.new("hello\nworld")
  # buffer.line_count                                       # => 2
  # buffer.insert(Calamus::Coord.new(1), "big ")            # => {1, 0}...{1, 4}
  # buffer.string(Calamus::Coord.new(1)...buffer.end_coord) # => "big world\n"
  # ```
  class Buffer < Scope
    # Returns `true` if modifying raises `ReadOnlyError`.
    property? read_only : Bool

    # Returns `true` if modifications are recorded for undo.
    #
    # A modification made while it is `false` clears the history, including
    # pending modifications: the text after it is the new initial state.
    property? undo_enabled : Bool

    property eol_format : EolFormat
    property bom : ByteOrderMark
    property final_eol : FinalEol

    @lines : Array(String)
    @changes : Array(Change)

    # Creates a buffer holding *text*, split after each `'\n'`. A newline is
    # appended when *text* does not end with one.
    def initialize(text : String, *, @read_only : Bool = false, @undo_enabled : Bool = true,
                   @eol_format : EolFormat = EolFormat::Lf, @bom : ByteOrderMark = ByteOrderMark::None,
                   @final_eol : FinalEol = FinalEol::Present)
      @lines = Buffer.split_lines(text)
      @changes = [Change.new(Change::Type::Insert, Coord.new, end_coord)]
    end

    # Creates a buffer holding *lines*.
    #
    # Raises `ArgumentError` unless every line is a single non-empty line
    # ending with `'\n'`. An empty array gives one empty line.
    def initialize(lines : Array(String), *, @read_only : Bool = false, @undo_enabled : Bool = true,
                   @eol_format : EolFormat = EolFormat::Lf, @bom : ByteOrderMark = ByteOrderMark::None,
                   @final_eol : FinalEol = FinalEol::Present)
      @lines = lines.empty? ? [EOL] : Buffer.validate_lines(lines)
      @changes = [Change.new(Change::Type::Insert, Coord.new, end_coord)]
    end

    private EOL              = "\n"
    private NO_LINES         = [] of String
    private NO_MODIFICATIONS = [] of Modification

    protected def self.split_lines(text : String) : Array(String)
      lines = text.lines(chomp: false)
      if lines.empty?
        lines << EOL
      elsif !lines.last.ends_with?('\n')
        lines[-1] = lines.last + EOL
      end
      lines
    end

    protected def self.validate_lines(lines : Array(String)) : Array(String)
      lines.each do |line|
        newline = line.byte_index('\n'.ord)
        unless newline && newline == line.bytesize - 1
          raise ArgumentError.new("buffer lines must end with a single '\\n': #{line.inspect}")
        end
      end
      lines.dup
    end

    def line_count : LineCount
      LineCount.new(@lines.size)
    end

    # Returns the text of *line*, including its final `'\n'`.
    @[AlwaysInline]
    def [](line : LineCount | Int) : String
      @lines[LineCount.new(line).to_i]
    end

    # Returns the length in bytes of *line*, including its final `'\n'`.
    @[AlwaysInline]
    def line_length(line : LineCount | Int) : ByteCount
      ByteCount.new(self[line].bytesize)
    end

    # Returns the byte at *coord*, which must be valid and not the end.
    @[AlwaysInline]
    def byte_at(coord : Coord) : UInt8
      @lines[coord.line.to_i].to_slice[coord.column.to_i]
    end

    # Returns the coordinate past the last line.
    def end_coord : Coord
      Coord.new(line_count)
    end

    # Returns the coordinate of the last byte, the final `'\n'`.
    def back_coord : Coord
      Coord.new(line_count - 1, ByteCount.new(@lines.last.bytesize) - 1)
    end

    # Returns `true` if *coord* addresses a byte of the buffer or its end.
    def valid?(coord : Coord) : Bool
      line = coord.line
      column = coord.column
      return false if line.negative? || column.negative?
      (line < line_count && column < line_length(line)) || (line == line_count && column.zero?)
    end

    def end?(coord : Coord) : Bool
      coord >= end_coord
    end

    # Returns the coordinate of the byte after *coord*.
    def next(coord : Coord) : Coord
      if coord.column < line_length(coord.line) - 1
        Coord.new(coord.line, coord.column + 1)
      else
        Coord.new(coord.line + 1)
      end
    end

    # Returns the coordinate of the byte before *coord*.
    def prev(coord : Coord) : Coord
      if coord.column.zero?
        Coord.new(coord.line - 1, line_length(coord.line - 1) - 1)
      else
        Coord.new(coord.line, coord.column - 1)
      end
    end

    # Returns the coordinate of the character after the one at *coord*.
    #
    # Characters are grapheme clusters, as a terminal draws them in cells.
    def char_next(coord : Coord) : Coord
      length = line_length(coord.line)
      if coord.column < length - 1
        column = Unicode.cluster_at(self[coord.line].to_slice, coord.column.to_i)[1]
        return Coord.new(coord.line, column) if column < length.to_i
      end
      Coord.new(coord.line + 1)
    end

    # Returns the coordinate of the character before the one at *coord*.
    def char_prev(coord : Coord) : Coord
      if coord.column.zero?
        Coord.new(coord.line - 1, line_length(coord.line - 1) - 1)
      else
        Coord.new(coord.line, Unicode.cluster_at(self[coord.line].to_slice, coord.column.to_i - 1)[0])
      end
    end

    # Returns the coordinate *count* bytes after *coord*, or before it when
    # *count* is negative, stopping at the begin or the end of the buffer.
    def advance(coord : Coord, count : ByteCount | Int) : Coord
      count = ByteCount.new(count).to_i
      if count > 0
        line = coord.line.to_i
        count += coord.column.to_i
        while count >= @lines.unsafe_fetch(line).bytesize
          count -= @lines.unsafe_fetch(line).bytesize
          line += 1
          return Coord.new(line) if line == @lines.size
        end
        Coord.new(line, count)
      elsif count < 0
        line = coord.line.to_i
        count += coord.column.to_i
        while count < 0
          line -= 1
          return Coord.new if line < 0
          count += @lines.unsafe_fetch(line).bytesize
        end
        Coord.new(line, count)
      else
        coord
      end
    end

    # Returns the number of bytes from *from* to *to*; negative when *to*
    # comes first.
    def distance(from : Coord, to : Coord) : ByteCount
      return -distance(to, from) if from > to
      return to.column - from.column if from.line == to.line
      result = line_length(from.line) - from.column
      line = from.line.to_i + 1
      while line < to.line.to_i
        result += @lines.unsafe_fetch(line).bytesize
        line += 1
      end
      result + to.column
    end

    # Returns the nearest coordinate of a byte of the buffer, never the end.
    def clamp(coord : Coord) : Coord
      return back_coord if coord > back_coord
      max_column = Math.max(line_length(coord.line).to_i - 1, 0)
      Coord.new(coord.line, coord.column.clamp(0, max_column))
    end

    # Returns the start of the character *offset* characters after *coord*, or
    # before it when *offset* is negative, stopping at the buffer's start and
    # its last character.
    def offset_coord(coord : Coord, offset : CharCount) : Coord
      count = offset.to_i
      if count < 0
        while count < 0 && coord > Coord.new
          coord = char_prev(coord)
          count += 1
        end
      else
        back = back_coord
        while count > 0 && coord < back
          coord = char_next(coord)
          count -= 1
        end
      end
      coord
    end

    # Returns the position *offset* lines below *coord*, or above it when
    # *offset* is negative, in the display column *coord* aims for.
    #
    # The result aims for that column so further vertical moves keep it.
    # Lines are clamped to the buffer; tabs advance to the next multiple of
    # *tabstop*. The result stays before the newline of a shorter line unless
    # *line_end* is true.
    def offset_coord(coord : CoordAndTarget, offset : LineCount | Int, tabstop : ColumnCount | Int, *, line_end : Bool = false) : CoordAndTarget
      tabstop = ColumnCount.new(tabstop)
      column = coord.target == -1 ? column(coord.coord, tabstop) : coord.target
      avoid_eol = !line_end && column < MAX_COLUMN
      line = (coord.line + offset).clamp(0, line_count.to_i - 1)
      max_byte = line_length(line) - 1
      max_column = column(Coord.new(line, max_byte), tabstop)
      final_column = column.min(avoid_eol ? max_column - 1 : max_column).max(ColumnCount.zero)
      byte = byte_at_column(DisplayCoord.new(line, final_column), tabstop).min(max_byte)
      CoordAndTarget.new(Coord.new(line, byte), column)
    end

    # Returns an iterator over the bytes of the buffer, at *coord*.
    #
    # The iterator must not be used after the buffer is modified.
    def iterator_at(coord : Coord) : BufferIterator
      BufferIterator.new(self, coord)
    end

    # Returns an iterator at the first byte.
    def begin : BufferIterator
      iterator_at(Coord.new)
    end

    # Returns an iterator past the last byte.
    def end : BufferIterator
      iterator_at(end_coord)
    end

    # Returns the text in *range*.
    def string(range : Range(Coord, Coord)) : String
      from = range.begin
      to = exclusive_end(range)
      return "" if from >= to
      if from.line == to.line
        return self[from.line].byte_slice(from.column.to_i, (to.column - from.column).to_i)
      end
      String.build((distance(from, to)).to_i) do |io|
        last = Math.min(to.line.to_i, @lines.size - 1)
        (from.line.to_i..last).each do |line|
          text = @lines.unsafe_fetch(line).to_slice
          start = line == from.line.to_i ? from.column.to_i : 0
          stop = line == to.line.to_i ? to.column.to_i : text.size
          io.write(text[start, stop - start])
        end
      end
    end

    # Writes the whole text to *io*.
    def to_s(io : IO) : Nil
      @lines.each { |line| io << line }
    end

    def inspect(io : IO) : Nil
      io << "#<" << self.class.name << " lines=" << @lines.size << '>'
    end

    # Returns the number of changes made so far, a timestamp for
    # `#changes_since`.
    def timestamp : Int32
      @changes.size
    end

    # Returns the changes made since *timestamp*, oldest first.
    #
    # The view is read-only and must not be kept across modifications.
    def changes_since(timestamp : Int) : ArrayView(Change)
      return ArrayView(Change).empty if timestamp >= @changes.size
      ArrayView.new(@changes, timestamp.to_i32)
    end

    # Inserts *content* at *pos* and returns the range of the inserted text.
    #
    # Inserting at the end of the buffer appends a `'\n'` to *content* when it
    # lacks one, so the buffer still ends with a newline.
    def insert(pos : Coord, content : String) : Range(Coord, Coord)
      check_writable
      return pos...pos if content.empty?
      text = end?(pos) && !content.ends_with?('\n') ? content + EOL : content
      record_modification(Modification::Type::Insert, pos, text)
      do_insert(pos, text)
    end

    # Erases the text in *range* and returns the coordinate where it started.
    #
    # Erasing up to the end of the buffer keeps the final `'\n'` unless the
    # erasure starts at the beginning of a line.
    def erase(range : Range(Coord, Coord)) : Coord
      check_writable
      from = range.begin
      to = exclusive_end(range)
      if end?(to)
        to = from.column != 0 || from == Coord.new ? back_coord : end_coord
      end
      return from if from >= to
      record_modification(Modification::Type::Erase, from, string(from...to))
      do_erase(from, to)
    end

    # Replaces the text in *range* with *content* and returns the range of the
    # new text.
    def replace(range : Range(Coord, Coord), content : String) : Range(Coord, Coord)
      check_writable
      from = range.begin
      to = exclusive_end(range)
      return from...to if same_text?(from, to, content)
      if end?(to) && !content.empty? && content.ends_with?('\n')
        start = insert(erase(from...back_coord), content.byte_slice(0, content.bytesize - 1)).begin
        return start...end_coord
      end
      insert(erase(from...to), content)
    end

    private def exclusive_end(range : Range(Coord, Coord)) : Coord
      range.excludes_end? ? range.end : char_next(range.end)
    end

    private def check_writable : Nil
      raise ReadOnlyError.new if @read_only
    end

    private def same_text?(from : Coord, to : Coord, content : String) : Bool
      return false unless distance(from, to) == content.bytesize
      it = iterator_at(from)
      content.each_byte do |byte|
        return false unless it.value == byte
        it = it.succ
      end
      true
    end

    protected def do_insert(pos : Coord, content : String) : Range(Coord, Coord)
      return pos...pos if content.empty?
      # Lines always end with '\n', so inserting at the end appends lines.
      at_end = end?(pos)
      line_index = pos.line.to_i
      if at_end
        prefix = suffix = Bytes.empty
      else
        current = @lines.unsafe_fetch(line_index).to_slice
        prefix = current[0, pos.column.to_i]
        suffix = current[pos.column.to_i..]
      end

      bytes = content.to_slice
      new_lines = [] of String
      start = 0
      while newline = content.byte_index('\n'.ord, start)
        piece = bytes[start, newline + 1 - start]
        new_lines << build_line(start == 0 ? prefix : Bytes.empty, piece, Bytes.empty, content)
        start = newline + 1
      end
      if start == 0
        new_lines << build_line(prefix, bytes, suffix, content)
      elsif start < bytes.size || !suffix.empty?
        new_lines << build_line(bytes[start..], suffix, Bytes.empty, nil)
      end

      if at_end
        @lines.concat(new_lines)
      else
        @lines[line_index, 1] = new_lines
      end

      last_line = pos.line + new_lines.size - 1
      end_pos = at_end ? end_coord : Coord.new(last_line, line_length(last_line) - suffix.size)
      @changes << Change.new(Change::Type::Insert, pos, end_pos)
      pos...end_pos
    end

    protected def do_erase(from : Coord, to : Coord) : Coord
      return from if from == to
      prefix = self[from.line].to_slice[0, from.column.to_i]
      suffix = to.line == line_count ? Bytes.empty : self[to.line].to_slice[to.column.to_i..]
      new_line = prefix.empty? && suffix.empty? ? nil : build_line(prefix, suffix, Bytes.empty, nil)
      @lines[from.line.to_i, (to.line - from.line).to_i] = NO_LINES
      @changes << Change.new(Change::Type::Erase, from, to)
      @lines[from.line.to_i] = new_line if new_line
      from
    end

    protected def apply_modification(modification : Modification) : Nil
      coord = modification.coord
      content = modification.content
      case modification.type
      in .insert?
        do_insert(coord, content)
      in .erase?
        do_erase(coord, advance(coord, content.bytesize))
      end
    end

    # Returns the line *prefix* + *middle* + *suffix*, reusing *source* when
    # *middle* is all of it and the rest is empty.
    private def build_line(prefix : Bytes, middle : Bytes, suffix : Bytes, source : String?) : String
      if source && prefix.empty? && suffix.empty? && middle.size == source.bytesize
        return source
      end
      size = prefix.size + middle.size + suffix.size
      String.new(size) do |buffer|
        prefix.copy_to(buffer, prefix.size)
        middle.copy_to(buffer + prefix.size, middle.size)
        suffix.copy_to(buffer + prefix.size + middle.size, suffix.size)
        {size, 0}
      end
    end
  end
end
