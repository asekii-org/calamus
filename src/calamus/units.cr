module Calamus
  # Defines a strongly typed count wrapping an `Int32`. A count only mixes with
  # its own type or plain integers, so lines, bytes, characters and display
  # columns cannot be confused. The wrapper has no runtime cost.
  private macro define_count(name, description)
    # {{description.id}}
    #
    # Arithmetic and comparisons accept the same count type or a plain integer.
    struct {{name}}
      include Comparable({{name}})
      include Comparable(Int32)

      # Returns the wrapped value.
      getter to_i : Int32

      # Creates a count of *value*.
      def initialize(value : Int)
        @to_i = value.to_i32
      end

      # :ditto:
      def self.new(value : {{name}}) : {{name}}
        value
      end

      # Returns the zero count.
      def self.zero : {{name}}
        new(0)
      end

      {% for op in %w(+ - * // %) %}
        # Returns the count `self {{op.id}} other`.
        @[AlwaysInline]
        def {{op.id}}(other : {{name}} | Int) : {{name}}
          {{name}}.new(@to_i {{op.id}} {{name}}.new(other).to_i)
        end
      {% end %}

      # Returns the quotient truncated toward zero.
      @[AlwaysInline]
      def tdiv(other : {{name}} | Int) : {{name}}
        {{name}}.new(@to_i.tdiv({{name}}.new(other).to_i))
      end

      # Returns the negated count.
      @[AlwaysInline]
      def - : {{name}}
        {{name}}.new(-@to_i)
      end

      # Returns the absolute count.
      def abs : {{name}}
        {{name}}.new(@to_i.abs)
      end

      # Returns the count plus one.
      def succ : {{name}}
        {{name}}.new(@to_i + 1)
      end

      # Returns the count minus one.
      def pred : {{name}}
        {{name}}.new(@to_i - 1)
      end

      def zero? : Bool
        @to_i == 0
      end

      def positive? : Bool
        @to_i > 0
      end

      def negative? : Bool
        @to_i < 0
      end

      @[AlwaysInline]
      def <=>(other : {{name}}) : Int32
        @to_i <=> other.to_i
      end

      @[AlwaysInline]
      def <=>(other : Int32) : Int32
        @to_i <=> other
      end

      @[AlwaysInline]
      def ==(other : {{name}}) : Bool
        @to_i == other.to_i
      end

      @[AlwaysInline]
      def ==(other : Int32) : Bool
        @to_i == other
      end

      # Returns the smaller of the two counts.
      def min(other : {{name}}) : {{name}}
        self <= other ? self : other
      end

      # Returns the larger of the two counts.
      def max(other : {{name}}) : {{name}}
        self >= other ? self : other
      end

      # Returns the count limited to *min*..*max*.
      def clamp(min : {{name}} | Int, max : {{name}} | Int) : {{name}}
        {{name}}.new(@to_i.clamp({{name}}.new(min).to_i, {{name}}.new(max).to_i))
      end

      def hash(hasher)
        @to_i.hash(hasher)
      end

      def to_s(io : IO) : Nil
        @to_i.to_s(io)
      end

      def inspect(io : IO) : Nil
        @to_i.to_s(io)
      end
    end
  end

  define_count LineCount, "A number of lines, or a line index."
  define_count ByteCount, "A number of bytes, or a byte offset in a line."
  define_count CharCount, "A number of code points."
  define_count ColumnCount, "A number of display columns."

  # Column target meaning "as far right as possible", kept by vertical moves
  # that started at the end of a line.
  MAX_COLUMN = ColumnCount.new(Int32::MAX)

  # Column target meaning "as far right as possible, not past the end of line".
  MAX_NON_EOL_COLUMN = ColumnCount.new(Int32::MAX - 1)
end
