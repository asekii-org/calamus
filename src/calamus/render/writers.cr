module Calamus::Markdown
  # The SGR state of a terminal pen, read from the sequences written through it; a port of ultraviolet's
  # `Style` as `ReadStyle` fills it.
  struct Pen
    # The attribute codes in the order `#to_s` writes them.
    ATTRIBUTES = {1, 2, 3, 5, 6, 7, 8, 9}

    @attributes = Set(Int32).new
    @underline : String? = nil
    @foreground : String? = nil
    @background : String? = nil
    @underline_color : String? = nil

    # Returns whether no attribute or color is set.
    def zero? : Bool
      @attributes.empty? && @underline.nil? && @foreground.nil? && @background.nil? && @underline_color.nil?
    end

    # Applies the parameters of an SGR sequence, *params* as written between `CSI` and `m`.
    def apply(params : String) : Nil
      list = Pen.parse(params)
      if list.empty?
        reset
        return
      end
      i = 0
      while i < list.size
        param, more = list[i]
        param = 0 if param < 0
        case param
        when 0 then reset
        when 1, 2, 3, 5, 6, 7, 8, 9
          @attributes << param
        when 4
          if more && i + 1 < list.size && (0..5).includes?(list[i + 1][0])
            i += 1
            style = list[i][0]
            @underline = style == 0 ? nil : (style == 1 ? "4" : "4:#{style}")
          else
            @underline = "4"
          end
        when 22     then @attributes.delete(1); @attributes.delete(2)
        when 23     then @attributes.delete(3)
        when 24     then @underline = nil
        when 25     then @attributes.delete(5); @attributes.delete(6)
        when 27     then @attributes.delete(7)
        when 28     then @attributes.delete(8)
        when 29     then @attributes.delete(9)
        when 30..37 then @foreground = param.to_s
        when 38, 48, 58
          color, used = Pen.extended_color(list, i)
          if color
            case param
            when 38 then @foreground = "38;#{color.join(';')}"
            when 48 then @background = "48;#{color.join(';')}"
            else
              # Joined with colons, so a terminal that does not know 58 skips the color as a whole.
              @underline_color = color.size == 2 ? "58:#{color.join(':')}" : "58:2::#{color[1..].join(':')}"
            end
            i += used - 1
          end
        when 39       then @foreground = nil
        when 40..47   then @background = param.to_s
        when 49       then @background = nil
        when 59       then @underline_color = nil
        when 90..97   then @foreground = param.to_s
        when 100..107 then @background = param.to_s
        end
        i += 1
      end
    end

    # Returns the sequence that sets this pen, `"\e[m"` for the zero pen.
    def to_s(io : IO) : Nil
      parts = [] of String
      ATTRIBUTES.each { |code| parts << code.to_s if @attributes.includes?(code) }
      @underline.try { |u| parts << u }
      @foreground.try { |c| parts << c }
      @background.try { |c| parts << c }
      @underline_color.try { |c| parts << c }
      io << "\e[" << parts.join(';') << 'm'
    end

    private def reset : Nil
      @attributes = Set(Int32).new
      @underline = @foreground = @background = @underline_color = nil
    end

    # Splits SGR parameters into values (-1 when missing), each flagged when a `:` subparameter follows.
    protected def self.parse(params : String) : Array({Int32, Bool})
      list = [] of {Int32, Bool}
      return list if params.empty?
      params.split(';').each do |group|
        subs = group.split(':')
        subs.each_with_index do |sub, j|
          list << {sub.empty? ? -1 : (sub.to_i? || 0), j < subs.size - 1}
        end
      end
      list
    end

    # Returns the `[5, n]` or `[2, r, g, b]` color after the 38, 48 or 58 at *i*, and how many parameters it
    # took. Joined with colons, an RGB color can hold a color space before its channels.
    protected def self.extended_color(list : Array({Int32, Bool}), i : Int32) : {Array(Int32)?, Int32}
      return {nil, 0} if i + 1 >= list.size
      case list[i + 1][0]
      when 5
        return {nil, 0} if i + 2 >= list.size
        {[5, list[i + 2][0].clamp(0, 255)], 3}
      when 2
        return {nil, 0} if i + 4 >= list.size
        joined = 0
        while list[i + joined]?.try(&.[1])
          joined += 1
        end
        first = joined >= 5 ? 3 : 2
        rgb = (first..first + 2).map { |k| list[i + k][0].clamp(0, 255) }
        {[2] + rgb, Math.max(joined + 1, 5)}
      else
        {nil, 0}
      end
    end
  end

  # Passes bytes through, closing the pen and hyperlink before each newline and reopening them after it, as
  # lipgloss's `WrapWriter` does.
  class WrapWriter < IO
    private enum State
      Ground
      Escape
      CSI
      OSC
      OSCEscape
      Text
      TextEscape
    end

    # The current pen.
    getter pen = Pen.new
    # The current hyperlink as its parameters and URL, or `nil`.
    getter link : {String, String}? = nil

    @state = State::Ground
    @sequence = IO::Memory.new
    @private = false

    def initialize(@io : IO)
    end

    # :nodoc:
    def read(slice : Bytes) : Int32
      raise IO::Error.new("write-only")
    end

    # :nodoc:
    def write(slice : Bytes) : Nil
      slice.each { |b| put(b) }
    end

    # Writes one byte.
    def put(b : UInt8) : Nil
      advance(b)
      finish if b == '\n'.ord
      @io.write_byte(b)
      if b == '\n'.ord
        @link.try { |(params, url)| @io << "\e]8;" << params << ';' << url << '\a' }
        @io << @pen unless @pen.zero?
      end
    end

    # Writes the resets of an open pen and hyperlink.
    def finish : Nil
      @io << Ansi::RESET unless @pen.zero?
      @io << "\e]8;;\a" if @link
    end

    private def advance(b : UInt8) : Nil
      case @state
      in .ground?
        @state = State::Escape if b == 0x1b
      in .escape?
        case b
        when '['.ord
          @state = State::CSI
          @sequence.clear
          @private = false
        when ']'.ord
          @state = State::OSC
          @sequence.clear
        when 'P'.ord, 'X'.ord, '^'.ord, '_'.ord
          @state = State::Text
        when 0x1b
        else
          @state = State::Ground
        end
      in .csi?
        if b == 0x1b
          @state = State::Escape
        elsif 0x40 <= b <= 0x7e
          @pen.apply(@sequence.to_s) if b == 'm'.ord && !@private
          @state = State::Ground
        elsif b.in?('<'.ord, '='.ord, '>'.ord, '?'.ord) || (0x20 <= b <= 0x2f)
          @private = true
        elsif 0x30 <= b <= 0x3b
          @sequence.write_byte(b)
        end
      in .osc?
        if b == 0x07
          osc
          @state = State::Ground
        elsif b == 0x1b
          @state = State::OSCEscape
        else
          @sequence.write_byte(b)
        end
      in .osc_escape?
        osc if b == '\\'.ord
        @state = b == 0x1b ? State::Escape : State::Ground
      in .text?
        if b == 0x07
          @state = State::Ground
        elsif b == 0x1b
          @state = State::TextEscape
        end
      in .text_escape?
        @state = b == '\\'.ord ? State::Ground : State::Text
      end
    end

    private def osc : Nil
      data = @sequence.to_s
      return unless data.starts_with?("8;")
      parts = data.split(';')
      return unless parts.size == 3
      @link = parts[1].empty? && parts[2].empty? ? nil : {parts[1], parts[2]}
    end
  end

  # Pads every line written through it to a width with a pad function, as glamour's `PaddingWriter` does. The
  # pad function writes to the underlying output directly, before the newline passes.
  class PaddingWriter < IO
    @cache = IO::Memory.new

    def initialize(io : IO, @padding : Int32, &@pad : ->)
      @wrap = WrapWriter.new(io)
    end

    # :nodoc:
    def read(slice : Bytes) : Int32
      raise IO::Error.new("write-only")
    end

    # :nodoc:
    def write(slice : Bytes) : Nil
      slice.each do |b|
        if b == '\n'.ord
          if @padding > 0
            width = Ansi.width(@cache.to_s)
            (@padding - width).times { @pad.call } if width < @padding
          end
          @cache.clear
        else
          @cache.write_byte(b)
        end
        @wrap.put(b)
      end
    end

    # Writes the resets of an open pen and hyperlink.
    def finish : Nil
      @wrap.finish
    end
  end

  # Indents every line written through it with an indent function, closing and reopening the pen around the
  # indentation, as glamour's `IndentWriter` does.
  class IndentWriter < IO
    @skip = false

    def initialize(@io : IO, @indent : Int32, &@indent_func : ->)
      @wrap = WrapWriter.new(@io)
    end

    # :nodoc:
    def read(slice : Bytes) : Int32
      raise IO::Error.new("write-only")
    end

    # :nodoc:
    def write(slice : Bytes) : Nil
      slice.each do |b|
        unless @skip
          pen = @wrap.pen
          link = @wrap.link
          @wrap.finish
          @indent.times { @indent_func.call }
          @skip = true
          @io << pen unless pen.zero?
          link.try { |(params, url)| @io << "\e]8;" << params << ';' << url << '\a' }
        end
        @skip = false if b == '\n'.ord
        @wrap.put(b)
      end
    end

    # Writes the resets of an open pen and hyperlink, then finishes a `PaddingWriter` below.
    def finish : Nil
      @wrap.finish
      @io.as?(PaddingWriter).try &.finish
    end
  end
end
