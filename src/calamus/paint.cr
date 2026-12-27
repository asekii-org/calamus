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
end
