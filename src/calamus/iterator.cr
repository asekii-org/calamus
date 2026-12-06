module Calamus
  # Raised by a `BufferIterator` used after its buffer was modified, when
  # built with `-Dtextedit_checks`.
  class StaleIteratorError < Exception
    def initialize(message = "buffer iterator used after the buffer was modified")
      super
    end
  end

  # A position over the bytes of a `Buffer`, moving across lines.
  #
  # Iterators are values: moving returns a new iterator. They compare by
  # coordinate and must not be used after the buffer is modified. Built with
  # `-Dtextedit_checks`, reading or moving such an iterator raises
  # `StaleIteratorError`.
  # ```
  # buffer = Calamus::Buffer.new("ab\ncd\n")
  # it = buffer.iterator_at(Calamus::Coord.new(0, 2))
  # it.value.chr      # => '\n'
  # it.succ.coord     # => {1, 0}
  # (buffer.end - it) # => 4
  # ```
  struct BufferIterator
    include Comparable(BufferIterator)

    getter coord : Coord

    @buffer : Buffer
    @line : Bytes

    # Creates an iterator at *coord* in *buffer*.
    {% if flag?(:textedit_checks) %}
      @timestamp : Int32

      protected def initialize(@buffer : Buffer, @coord : Coord)
        @line = @coord.line < @buffer.line_count ? @buffer[@coord.line].to_slice : Bytes.empty
        @timestamp = @buffer.timestamp
      end
    {% else %}
      protected def initialize(@buffer : Buffer, @coord : Coord)
        @line = @coord.line < @buffer.line_count ? @buffer[@coord.line].to_slice : Bytes.empty
      end
    {% end %}

    def buffer : Buffer
      @buffer
    end

    # Returns the byte at the iterator, which must not be at the end.
    @[AlwaysInline]
    def value : UInt8
      check_current
      @line[@coord.column.to_i]
    end

    # Returns the byte *offset* bytes after the iterator.
    def [](offset : ByteCount | Int) : UInt8
      check_current
      @buffer.byte_at(@buffer.advance(@coord, offset))
    end

    # Returns the iterator at the next byte.
    @[AlwaysInline]
    def succ : BufferIterator
      it = self
      it.step_forward
      it
    end

    # Returns the iterator at the previous byte.
    @[AlwaysInline]
    def pred : BufferIterator
      it = self
      it.step_backward
      it
    end

    protected def step_forward : Nil
      check_current
      column = @coord.column + 1
      if column == @line.size
        line = @coord.line + 1
        @line = line < @buffer.line_count ? @buffer[line].to_slice : Bytes.empty
        @coord = Coord.new(line)
      else
        @coord = Coord.new(@coord.line, column)
      end
    end

    protected def step_backward : Nil
      check_current
      if @coord.column.zero?
        line = @coord.line - 1
        @line = @buffer[line].to_slice
        @coord = Coord.new(line, @line.size - 1)
      else
        @coord = Coord.new(@coord.line, @coord.column - 1)
      end
    end

    # Returns the iterator *count* bytes after this one.
    def +(count : ByteCount | Int) : BufferIterator
      check_current
      BufferIterator.new(@buffer, @buffer.advance(@coord, count))
    end

    # Returns the iterator *count* bytes before this one.
    def -(count : ByteCount | Int) : BufferIterator
      check_current
      BufferIterator.new(@buffer, @buffer.advance(@coord, -ByteCount.new(count)))
    end

    # Returns the number of bytes from *other* to this iterator.
    def -(other : BufferIterator) : Int32
      @buffer.distance(other.coord, @coord).to_i
    end

    @[AlwaysInline]
    def <=>(other : BufferIterator) : Int32
      @coord <=> other.coord
    end

    @[AlwaysInline]
    def ==(other : BufferIterator) : Bool
      @coord == other.coord
    end

    def hash(hasher)
      @coord.hash(hasher)
    end

    @[AlwaysInline]
    private def check_current : Nil
      {% if flag?(:textedit_checks) %}
        raise StaleIteratorError.new unless @timestamp == @buffer.timestamp
      {% end %}
    end

    def inspect(io : IO) : Nil
      io << "#<" << self.class.name << ' ' << @coord << '>'
    end
  end
end
