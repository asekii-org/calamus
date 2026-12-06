require "spec"
require "../src/calamus"

include Calamus

KAKOUNE_LINES = ["allo ?\n", "mais que fais la police\n", " hein ?\n", " youpi\n"]

def kakoune_buffer : Buffer
  Buffer.new(KAKOUNE_LINES.dup)
end

def lines_of(buffer : Buffer) : Array(String)
  Array.new(buffer.line_count.to_i) { |i| buffer[i] }
end

def text_of(buffer : Buffer) : String
  lines_of(buffer).join
end

def sel(anchor_line : Int, anchor_column : Int, cursor_line : Int = anchor_line, cursor_column : Int = anchor_column) : Selection
  Selection.new(Coord.new(anchor_line, anchor_column), Coord.new(cursor_line, cursor_column))
end

# Returns a list over a buffer of *text* without Kakoune's test markers `%(` and `)`,
# selecting each marked span, or the first character when none is
# marked.
def marked_list(text : String) : SelectionList
  plain = String::Builder.new
  coords = [] of Coord
  line = 0
  column = 0
  index = 0
  while index < text.bytesize
    byte = text.byte_at(index)
    if byte == '%'.ord && index + 1 < text.bytesize && text.byte_at(index + 1) == '('.ord
      coords << Coord.new(line, column)
      index += 2
    elsif byte == ')'.ord && coords.size.odd?
      coords << Coord.new(line, column)
      index += 1
    else
      plain.write_byte(byte)
      if byte == '\n'.ord
        line += 1
        column = 0
      else
        column += 1
      end
      index += 1
    end
  end
  buffer = Buffer.new(plain.to_s)
  selections = coords.each_slice(2).map { |pair| Selection.new(pair[0], buffer.char_prev(pair[1])) }.to_a
  selections << Selection.new(Coord.new) if selections.empty?
  SelectionList.new(buffer, selections)
end
