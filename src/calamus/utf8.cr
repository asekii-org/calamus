module Calamus
  # :nodoc:
  # UTF-8 navigation over byte iterators.
  #
  # An iterator is a struct providing `value : UInt8`, `succ`, `pred`, `==`
  # and `<=>`; `BufferIterator` and `Utf8::SliceIterator` qualify. Invalid
  # sequences pass through: a stray byte decodes to a negative codepoint
  # (`Char#ord` between -128 and -1) that matches nothing and is one column
  # wide, and a truncated sequence decodes to its partial value.
  module Utf8
    extend self

    # Byte position in a `Bytes` view.
    struct SliceIterator
      include Comparable(SliceIterator)

      getter bytes : Bytes
      getter index : Int32

      def initialize(@bytes : Bytes, @index : Int32 = 0)
      end

      @[AlwaysInline]
      def value : UInt8
        @bytes[@index]
      end

      @[AlwaysInline]
      def succ : SliceIterator
        SliceIterator.new(@bytes, @index + 1)
      end

      @[AlwaysInline]
      def pred : SliceIterator
        SliceIterator.new(@bytes, @index - 1)
      end

      def +(offset : Int) : SliceIterator
        SliceIterator.new(@bytes, @index + offset)
      end

      def -(offset : Int) : SliceIterator
        SliceIterator.new(@bytes, @index - offset)
      end

      def -(other : SliceIterator) : Int32
        @index - other.index
      end

      @[AlwaysInline]
      def <=>(other : SliceIterator) : Int32
        @index <=> other.index
      end

      @[AlwaysInline]
      def ==(other : SliceIterator) : Bool
        @index == other.index
      end
    end

    # Returns iterators to the start and the end of *bytes*.
    def iterators(bytes : Bytes) : {SliceIterator, SliceIterator}
      {SliceIterator.new(bytes, 0), SliceIterator.new(bytes, bytes.size)}
    end

    @[AlwaysInline]
    def character_start?(byte : UInt8) : Bool
      byte & 0xC0_u8 != 0x80_u8
    end

    # Returns the length of the sequence a lead *byte* starts; 1 when invalid.
    def codepoint_size(byte : UInt8) : Int32
      if byte & 0x80_u8 == 0
        1
      elsif byte & 0xE0_u8 == 0xC0_u8
        2
      elsif byte & 0xF0_u8 == 0xE0_u8
        3
      elsif byte & 0xF8_u8 == 0xF0_u8
        4
      else
        1
      end
    end

    # Returns the encoded length of *cp*; 0 when it is not encodable.
    def codepoint_size(cp : Char) : Int32
      ord = cp.ord
      if ord < 0
        0
      elsif ord <= 0x7F
        1
      elsif ord <= 0x7FF
        2
      elsif ord <= 0xFFFF
        3
      elsif ord <= 0x10FFFF
        4
      else
        0
      end
    end

    # Decodes the codepoint at *it*, which must not be *end_it*. Returns it and
    # the iterator past its last byte.
    @[AlwaysInline]
    def read(it : I, end_it : I) : {Char, I} forall I
      byte = it.value
      it = it.succ
      return {byte.unsafe_chr, it} if byte < 0x80_u8
      read_multibyte(it, end_it, byte)
    end

    private def read_multibyte(it : I, end_it : I, byte : UInt8) : {Char, I} forall I
      return {invalid(byte), it} if it == end_it
      lead = byte.to_i32

      if byte & 0xE0_u8 == 0xC0_u8
        cp = ((lead & 0x1F) << 6) | (it.value & 0x3F)
        return {cp.unsafe_chr, it.succ}
      end

      if byte & 0xF0_u8 == 0xE0_u8
        cp = ((lead & 0x0F) << 12) | ((it.value.to_i32 & 0x3F) << 6)
        it = it.succ
        return {cp.unsafe_chr, it} if it == end_it
        cp |= it.value & 0x3F
        return {cp.unsafe_chr, it.succ}
      end

      if byte & 0xF8_u8 == 0xF0_u8
        cp = ((lead & 0x0F) << 18) | ((it.value.to_i32 & 0x3F) << 12)
        it = it.succ
        return {cp.unsafe_chr, it} if it == end_it
        cp |= (it.value.to_i32 & 0x3F) << 6
        it = it.succ
        return {cp.unsafe_chr, it} if it == end_it
        cp |= it.value & 0x3F
        return {cp.unsafe_chr, it.succ}
      end

      {invalid(byte), it}
    end

    # Stray bytes decode like a C `char`: negative, so they match no class.
    @[AlwaysInline]
    private def invalid(byte : UInt8) : Char
      byte.to_i8!.to_i32.unsafe_chr
    end

    # Returns the codepoint at *it*, which must not be *end_it*.
    @[AlwaysInline]
    def codepoint(it : I, end_it : I) : Char forall I
      read(it, end_it)[0]
    end

    # Returns the first byte of the character after the one at *it*.
    def next(it : I, end_it : I) : I forall I
      it = it.succ unless it == end_it
      while it != end_it && !character_start?(it.value)
        it = it.succ
      end
      it
    end

    # Returns *it* if it starts a character, else the next character start.
    def finish(it : I, end_it : I) : I forall I
      while it != end_it && !character_start?(it.value)
        it = it.succ
      end
      it
    end

    # Returns the first byte of the character before the one at *it*.
    def previous(it : I, begin_it : I) : I forall I
      it = it.pred unless it == begin_it
      while it != begin_it && !character_start?(it.value)
        it = it.pred
      end
      it
    end

    # Returns the first byte of the character containing *it*.
    def character_start(it : I, begin_it : I) : I forall I
      while it != begin_it && !character_start?(it.value)
        it = it.pred
      end
      it
    end

    # Returns the first byte of the *count*th character after *it*, or before
    # it when *count* is negative. *limit* is the end, or the begin when moving
    # backward.
    def advance(it : I, limit : I, count : CharCount) : I forall I
      return it if it == limit
      d = count.to_i
      if d < 0
        while it != limit && d != 0
          it = previous(it, limit)
          d += 1
        end
      else
        while it != limit && d != 0
          it = self.next(it, limit)
          d -= 1
        end
      end
      it
    end

    # Returns the number of characters between *begin_it* and *end_it*.
    def distance(begin_it : I, end_it : I) : CharCount forall I
      dist = 0
      while begin_it != end_it
        dist += 1 if character_start?(begin_it.value)
        begin_it = begin_it.succ
      end
      CharCount.new(dist)
    end

    # Returns the codepoint ending at *it*, or `nil` at *begin_it*.
    def prev_codepoint(it : I, begin_it : I) : Char? forall I
      return nil if it <= begin_it
      codepoint(character_start(it.pred, begin_it), it)
    end

    # Returns the codepoint ending at byte *index* of *bytes*, or `nil` at 0.
    def prev_codepoint(bytes : Bytes, index : Int32) : Char?
      begin_it = SliceIterator.new(bytes, 0)
      prev_codepoint(SliceIterator.new(bytes, index), begin_it)
    end

    # Returns the codepoint at byte *index* of *bytes*, which must be in range.
    def codepoint(bytes : Bytes, index : Int32) : Char
      codepoint(SliceIterator.new(bytes, index), SliceIterator.new(bytes, bytes.size))
    end

    # Appends the encoding of *cp* to *io*. Codepoints past U+10FFFF encode
    # with the 4-byte pattern; negative ones write their low byte.
    def encode(cp : Char, io : IO) : Nil
      ord = cp.ord
      if ord < 0
        io.write_byte(ord.to_u8!)
      elsif ord < 0x80
        io.write_byte(ord.to_u8)
      elsif ord < 0x800
        io.write_byte((0xC0 | (ord >> 6)).to_u8!)
        io.write_byte((0x80 | (ord & 0x3F)).to_u8!)
      elsif ord < 0x10000
        io.write_byte((0xE0 | (ord >> 12)).to_u8!)
        io.write_byte((0x80 | ((ord >> 6) & 0x3F)).to_u8!)
        io.write_byte((0x80 | (ord & 0x3F)).to_u8!)
      else
        io.write_byte((0xF0 | ((ord >> 18) & 0x07)).to_u8!)
        io.write_byte((0x80 | ((ord >> 12) & 0x3F)).to_u8!)
        io.write_byte((0x80 | ((ord >> 6) & 0x3F)).to_u8!)
        io.write_byte((0x80 | (ord & 0x3F)).to_u8!)
      end
    end
  end
end
