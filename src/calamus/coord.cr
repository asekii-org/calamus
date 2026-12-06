module Calamus
  # A position in a `Buffer`: a line index and a byte offset in that line.
  #
  # Coordinates order by line, then by column. The end of a buffer is
  # `{line_count, 0}`, one past its last line.
  #
  # ```
  # Calamus::Coord.new(2, 5) < Calamus::Coord.new(3) # => true
  # ```
  struct Coord
    include Comparable(Coord)

    getter line : LineCount
    getter column : ByteCount

    # Creates the coordinate of byte *column* in *line*.
    def initialize(line : LineCount | Int = 0, column : ByteCount | Int = 0)
      @line = LineCount.new(line)
      @column = ByteCount.new(column)
    end

    # Returns the component-wise sum.
    def +(other : Coord) : Coord
      Coord.new(@line + other.line, @column + other.column)
    end

    # Returns the component-wise difference.
    def -(other : Coord) : Coord
      Coord.new(@line - other.line, @column - other.column)
    end

    @[AlwaysInline]
    def <=>(other : Coord) : Int32
      cmp = @line <=> other.line
      cmp == 0 ? @column <=> other.column : cmp
    end

    @[AlwaysInline]
    def ==(other : Coord) : Bool
      @line == other.line && @column == other.column
    end

    # Returns a copy with the given components replaced.
    def copy_with(line : LineCount | Int = @line, column : ByteCount | Int = @column) : Coord
      Coord.new(line, column)
    end

    def hash(hasher)
      hasher = @line.hash(hasher)
      @column.hash(hasher)
    end

    def to_s(io : IO) : Nil
      io << '{' << @line << ", " << @column << '}'
    end

    def inspect(io : IO) : Nil
      to_s(io)
    end
  end

  # A position on screen: a line index and a display column.
  struct DisplayCoord
    include Comparable(DisplayCoord)

    getter line : LineCount
    getter column : ColumnCount

    # Creates the coordinate of display *column* in *line*.
    def initialize(line : LineCount | Int = 0, column : ColumnCount | Int = 0)
      @line = LineCount.new(line)
      @column = ColumnCount.new(column)
    end

    # Returns the component-wise sum.
    def +(other : DisplayCoord) : DisplayCoord
      DisplayCoord.new(@line + other.line, @column + other.column)
    end

    # Returns the component-wise difference.
    def -(other : DisplayCoord) : DisplayCoord
      DisplayCoord.new(@line - other.line, @column - other.column)
    end

    def <=>(other : DisplayCoord) : Int32
      cmp = @line <=> other.line
      cmp == 0 ? @column <=> other.column : cmp
    end

    def ==(other : DisplayCoord) : Bool
      @line == other.line && @column == other.column
    end

    def hash(hasher)
      hasher = @line.hash(hasher)
      @column.hash(hasher)
    end

    def to_s(io : IO) : Nil
      io << '{' << @line << ", " << @column << '}'
    end

    def inspect(io : IO) : Nil
      to_s(io)
    end
  end

  # A `Coord` with the display column that vertical moves aim for.
  #
  # The *target* keeps the column a cursor came from when it passes through
  # shorter lines; -1 means none. Comparisons and equality use the coordinate
  # only.
  struct CoordAndTarget
    include Comparable(CoordAndTarget)

    getter coord : Coord
    getter target : ColumnCount
    getter display_target : ColumnCount

    # Creates a position at *coord* aiming for *target*.
    def initialize(@coord : Coord = Coord.new, target : ColumnCount | Int = -1, display_target : ColumnCount | Int = -1)
      @target = ColumnCount.new(target)
      @display_target = ColumnCount.new(display_target)
    end

    # Creates a position at *line* and *column* aiming for *target*.
    def self.new(line : LineCount | Int, column : ByteCount | Int, target : ColumnCount | Int = -1, display_target : ColumnCount | Int = -1) : CoordAndTarget
      new(Coord.new(line, column), target, display_target)
    end

    def line : LineCount
      @coord.line
    end

    def column : ByteCount
      @coord.column
    end

    def <=>(other : CoordAndTarget) : Int32
      @coord <=> other.coord
    end

    def ==(other : CoordAndTarget) : Bool
      @coord == other.coord
    end

    def hash(hasher)
      @coord.hash(hasher)
    end

    def to_s(io : IO) : Nil
      @coord.to_s(io)
    end

    def inspect(io : IO) : Nil
      @coord.to_s(io)
      io << " target " << @target unless @target == -1
    end
  end
end
