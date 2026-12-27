require "./style"

module Calamus::Editing
  # A stretch of a row painted in a style: columns *from* up to *to*.
  record Paint, from : Int32, to : Int32, style : Style

  # Returns *text* with each of *paints*, sorted and apart, drawn over it; a stretch past the end pads the text.
  def self.paint(text : String, paints : Array(Paint)) : String
    return text if paints.empty?
    width = Ansi.width(text)
    last = paints.max_of(&.to)
    text += " " * (last - width) if last > width
    String.build do |io|
      at = 0
      paints.each do |p|
        next if p.to <= at
        from = Math.max(p.from, at)
        io << Ansi.cut(text, at, from) if from > at
        io << Ansi::RESET << p.style.render(Ansi.strip(Ansi.cut(text, from, p.to)))
        at = p.to
      end
      io << Ansi.truncate_left(text, at)
    end
  end

  # Returns the display width of the first *bytes* bytes of *line*.
  def self.width_at(line : String, bytes : Int32) : Int32
    Ansi.width(line.byte_slice(0, bytes.clamp(0, line.bytesize)))
  end

  # Returns the byte offset in *line* of the character that covers display column *col*, or the size of *line*
  # past its end.
  def self.byte_at(line : String, col : Int32) : Int32
    w = 0
    b = 0
    line.each_char do |c|
      cw = Ansi.width(c.to_s)
      return b if w + cw > col
      w += cw
      b += c.bytesize
    end
    line.bytesize
  end
end
