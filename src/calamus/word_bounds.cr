module Calamus
  # Returns the bytes where the first and last character of the word around byte
  # *column* of *line* start, or *column* twice when there is no word.
  def self.word_bounds(line : String, column : Int32) : {Int32, Int32}
    first = last = nil
    reader = Char::Reader.new(line)
    while reader.has_next?
      char = reader.current_char
      if char.alphanumeric? || char == '_'
        first ||= reader.pos
        last = reader.pos if reader.pos >= column
      else
        break if last || reader.pos >= column
        first = nil
      end
      reader.next_char
    end
    first && last ? {first, last} : {column, column}
  end
end
