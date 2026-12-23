module Calamus
  class Buffer
    # Returns the display column of *coord*, where tabs advance to the next
    # multiple of *tabstop*.
    #
    # A *coord* inside a character gives that character's column.
    def column(coord : Coord, tabstop : ColumnCount | Int) : ColumnCount
      tab = ColumnCount.new(tabstop).to_i
      bytes = self[coord.line].to_slice
      target = coord.column.to_i
      col = 0
      Unicode.each_cluster(bytes) do |start, size, width|
        break if start + size > target
        col = bytes.unsafe_fetch(start) == '\t'.ord ? (col // tab + 1) * tab : col + width
      end
      ColumnCount.new(col)
    end

    # Returns the display width of *line*, including its final `'\n'`.
    def column_length(line : LineCount | Int, tabstop : ColumnCount | Int) : ColumnCount
      column(Coord.new(line, Int32::MAX), tabstop)
    end

    # Returns the byte offset of the character covering display column
    # *coord* in its line, or the line length when the line is narrower.
    def byte_at_column(coord : DisplayCoord, tabstop : ColumnCount | Int) : ByteCount
      tab = ColumnCount.new(tabstop).to_i
      bytes = self[coord.line].to_slice
      target = coord.column.to_i
      col = 0
      Unicode.each_cluster(bytes) do |start, _, width|
        return ByteCount.new(start) if col >= target
        col = bytes.unsafe_fetch(start) == '\t'.ord ? (col // tab + 1) * tab : col + width
        return ByteCount.new(start) if col > target
      end
      ByteCount.new(bytes.size)
    end

    # Returns the number of characters in *range*.
    def char_length(range : Range(Coord, Coord)) : CharCount
      count = 0
      each_cluster(range.begin, exclusive_end(range)) { count += 1 }
      CharCount.new(count)
    end

    # Returns the display width of *range*, counting tabs as one column.
    def column_length(range : Range(Coord, Coord)) : ColumnCount
      width = 0
      each_cluster(range.begin, exclusive_end(range)) { |_, w| width += w }
      ColumnCount.new(width)
    end

    # Yields the line bytes and the width of each character starting in
    # *from*...*to*.
    private def each_cluster(from : Coord, to : Coord, & : Bytes, Int32 ->) : Nil
      from.line.to_i.upto(Math.min(to.line.to_i, line_count.to_i - 1)) do |line|
        first = line == from.line.to_i ? from.column.to_i : 0
        stop = line == to.line.to_i ? to.column.to_i : line_length(line).to_i
        next if first >= stop
        bytes = self[line].to_slice
        Unicode.each_cluster(bytes, Unicode.cluster_at(bytes, first)[0]) do |start, _, width|
          break if start >= stop
          yield bytes, width if start >= first
        end
      end
    end

    # Returns `true` if *coord* is at the beginning of a line.
    def bol?(coord : Coord) : Bool
      coord.column.zero?
    end

    # Returns `true` if *coord* is on the `'\n'` ending its line, or at the
    # end of the buffer.
    def eol?(coord : Coord) : Bool
      end?(coord) || line_length(coord.line) == coord.column + 1
    end

    # Returns `true` if a word starts at *coord*.
    def bow?(coord : Coord) : Bool
      it = iterator_at(coord)
      return false if it == self.end
      word = Unicode.word?(Utf8.codepoint(it, self.end))
      return word if coord == Coord.new
      prev = Utf8.prev_codepoint(it, self.begin)
      word && !(prev && Unicode.word?(prev))
    end

    # Returns `true` if a word ends just before *coord*.
    def eow?(coord : Coord) : Bool
      return false if end?(coord) || coord == Coord.new
      it = iterator_at(coord)
      prev = Utf8.prev_codepoint(it, self.begin)
      !!prev && Unicode.word?(prev) && !Unicode.word?(Utf8.codepoint(it, self.end))
    end
  end
end
