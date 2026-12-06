module Calamus
  # A read-only sequence of elements that a `Buffer`, `Selection` or
  # `SelectionHistory` keeps.
  #
  # A view stays valid after later modifications and keeps showing the
  # elements it was created with. `#map` and the other `Enumerable` methods
  # return an `Array`.
  struct ArrayView(T)
    include Indexable(T)

    getter size : Int32

    # :nodoc:
    # The owner only appends to *array* or replaces it, so the viewed range
    # never changes.
    def initialize(@array : Array(T), @start : Int32 = 0, @size : Int32 = array.size - start)
    end

    # Returns an empty view.
    def self.empty : ArrayView(T)
      new([] of T)
    end

    # :nodoc:
    def unsafe_fetch(index : Int) : T
      @array.unsafe_fetch(@start + index)
    end

    # Returns the view of *count* elements from *start*, or fewer at the end.
    #
    # Raises `IndexError` when *start* is outside the view and
    # `ArgumentError` when *count* is negative.
    def [](start : Int, count : Int) : ArrayView(T)
      raise ArgumentError.new("negative count: #{count}") if count < 0
      start += size if start < 0
      raise IndexError.new unless 0 <= start <= size
      ArrayView.new(@array, @start + start.to_i32, Math.min(count.to_i32, size - start.to_i32))
    end

    # Returns `true` if *other* holds equal elements in the same order.
    def ==(other : Indexable) : Bool
      equals?(other) { |element, other_element| element == other_element }
    end

    # :nodoc:
    def ==(other) : Bool
      false
    end

    # :nodoc:
    def hash(hasher)
      hasher = size.hash(hasher)
      each { |element| hasher = element.hash(hasher) }
      hasher
    end

    def to_s(io : IO) : Nil
      inspect(io)
    end

    def inspect(io : IO) : Nil
      io << '['
      join(io, ", ") { |element, inner| element.inspect(inner) }
      io << ']'
    end
  end
end
