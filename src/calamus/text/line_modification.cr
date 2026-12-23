module Calamus
  # A run of changed lines: *num_removed* lines at *old_line* in the old text
  # were replaced by *num_added* lines at *new_line* in the new text.
  #
  # A line edited in place counts as removed and added.
  struct LineModification
    getter old_line : LineCount
    getter new_line : LineCount
    getter num_removed : LineCount
    getter num_added : LineCount

    protected setter old_line : LineCount
    protected setter new_line : LineCount
    protected setter num_removed : LineCount
    protected setter num_added : LineCount

    def initialize(old_line : LineCount | Int, new_line : LineCount | Int,
                   num_removed : LineCount | Int, num_added : LineCount | Int)
      @old_line = LineCount.new(old_line)
      @new_line = LineCount.new(new_line)
      @num_removed = LineCount.new(num_removed)
      @num_added = LineCount.new(num_added)
    end

    # Returns how far lines after this run moved.
    def diff : LineCount
      @new_line - @old_line + @num_added - @num_removed
    end

    protected def self.new(change : Change) : LineModification
      lines = change.end.line - change.begin.line
      added = change.insert? ? lines : LineCount.zero
      removed = change.insert? ? LineCount.zero : lines
      unless change.begin.column.zero? && change.end.column.zero?
        added += 1
        removed += 1
      end
      new(change.begin.line, change.begin.line, removed, added)
    end
  end

  class Buffer
    private NO_LINE_MODIFICATIONS = [] of LineModification

    # Returns the lines changed since *timestamp*, as runs sorted by line.
    def line_modifications(timestamp : Int) : Array(LineModification)
      result = [] of LineModification
      changes_since(timestamp).each do |buffer_change|
        change = LineModification.new(buffer_change)
        pos = upper_bound(result, 0, change.new_line)
        if pos > 0 && change.new_line <= result[pos - 1].new_line + result[pos - 1].num_added
          pos -= 1
          merged = result[pos]
          removed_from_added = (merged.new_line + merged.num_added - change.new_line)
            .clamp(LineCount.zero, merged.num_added.min(change.num_removed))
          merged.num_removed += change.num_removed - removed_from_added
          merged.num_added += change.num_added - removed_from_added
          result[pos] = merged
        else
          change.old_line -= result[pos - 1].diff if pos > 0
          result.insert(pos, change)
        end

        following = pos + 1
        diff = buffer_change.end.line - buffer_change.begin.line
        if buffer_change.erase?
          erased_end = change.new_line + change.num_removed
          delete_end = upper_bound(result, following, erased_end)
          merged = result[pos]
          (following...delete_end).each do |index|
            swallowed = result[index]
            removed_from_added = swallowed.num_added.min(erased_end - swallowed.new_line)
            merged.num_removed += swallowed.num_removed - removed_from_added
            merged.num_added += swallowed.num_added - removed_from_added
          end
          result[pos] = merged
          result[following, delete_end - following] = NO_LINE_MODIFICATIONS
          shift_new_lines(result, following, -diff) unless diff.zero?
        elsif !diff.zero?
          shift_new_lines(result, following, diff)
        end
      end
      result
    end

    # Returns the index of the first modification from *start* whose new line
    # is after *line*.
    private def upper_bound(modifications : Array(LineModification), start : Int32, line : LineCount) : Int32
      (start...modifications.size).bsearch { |i| line < modifications.unsafe_fetch(i).new_line } || modifications.size
    end

    private def shift_new_lines(modifications : Array(LineModification), start : Int32, offset : LineCount) : Nil
      (start...modifications.size).each do |index|
        modification = modifications.unsafe_fetch(index)
        modification.new_line += offset
        modifications[index] = modification
      end
    end
  end

  # A sorted set of disjoint line ranges of a `Buffer` that follows its
  # modifications, such as the lines a cache is valid for.
  #
  # Every method first moves the ranges to follow the modifications made
  # since the last call: removed lines leave the ranges and added lines split
  # them.
  #
  # Ranges are exclusive `Range(LineCount, LineCount)`s. Methods taking a
  # range accept integer ranges too, and inclusive ones.
  #
  # ```
  # set = Calamus::LineRangeSet.new(buffer)
  # set.add_range(0...5) { }
  # set.add_range(3...8) { |added| added } # yields 5...8
  # set.to_a                               # => [0...8]
  # ```
  class LineRangeSet
    include Indexable(Range(LineCount, LineCount))

    getter buffer : Buffer
    @ranges = [] of Range(LineCount, LineCount)
    @timestamp : Int32

    private NO_RANGES = [] of Range(LineCount, LineCount)

    # Creates an empty set of lines of *buffer*.
    def initialize(@buffer : Buffer)
      @timestamp = buffer.timestamp
    end

    def size : Int32
      update
      @ranges.size
    end

    # :nodoc:
    def unsafe_fetch(index : Int) : Range(LineCount, LineCount)
      @ranges.unsafe_fetch(index)
    end

    # Replaces the contents with *range*.
    def reset(range : Range) : Nil
      update
      @ranges = [LineRangeSet.normalize(range)]
    end

    # Moves the ranges to follow the modifications made to `#buffer` since
    # the last call. Every other method calls it first.
    def update : Nil
      return if @timestamp == @buffer.timestamp
      modifications = @buffer.line_modifications(@timestamp)
      @timestamp = @buffer.timestamp
      update(modifications)
    end

    # :nodoc:
    # Moves the ranges to follow *modifications* without touching the
    # timestamp, for callers that compute modifications themselves.
    def update(modifications : Indexable(LineModification)) : Nil
      return if modifications.empty?
      index = 0
      while index < @ranges.size
        range_begin = @ranges[index].begin
        range_end = @ranges[index].end
        first = (0...modifications.size).bsearch { |i|
          m = modifications[i]
          m.old_line + m.num_removed >= range_begin
        } || modifications.size
        last = (0...modifications.size).bsearch { |i| range_end < modifications[i].old_line } || modifications.size

        if first == modifications.size
          offset = modifications[first - 1].diff
          @ranges[index] = (range_begin + offset)...(range_end + offset)
          index += 1
          next
        end

        offset = modifications[first].new_line - modifications[first].old_line
        range_begin += offset
        range_end += offset
        while first < last
          m = modifications[first]
          first += 1
          if m.num_removed.positive?
            range_begin = m.new_line.max(range_begin - m.num_removed) if m.new_line < range_begin
            range_end = m.new_line.max(range_begin.max(range_end - m.num_removed))
          end
          if m.num_added.positive?
            if range_begin >= m.new_line
              range_begin += m.num_added
            else
              @ranges.insert(index, range_begin...m.new_line)
              index += 1
              range_begin = m.new_line + m.num_added
            end
            range_end += m.num_added
          end
        end
        @ranges[index] = range_begin...range_end
        index += 1
      end
      @ranges.reject! { |range| range.begin >= range.end }
    end

    # Adds *range*, merging it with the ranges it touches, and yields each
    # part of it that was not in the set yet.
    def add_range(range : Range, & : Range(LineCount, LineCount) ->) : Nil
      update
      range = LineRangeSet.normalize(range)
      insert_at = lower_bound(range.begin)
      if insert_at == @ranges.size || @ranges[insert_at].begin > range.end
        yield range
      else
        range_begin = range.begin
        range_end = range.end
        pos = range_begin
        index = insert_at
        while index < @ranges.size && @ranges[index].begin <= range_end
          existing = @ranges[index]
          yield pos...existing.begin if pos < existing.begin
          range_begin = range_begin.min(existing.begin)
          range_end = range_end.max(existing.end)
          pos = existing.end
          index += 1
        end
        @ranges[insert_at, index - insert_at] = NO_RANGES
        yield pos...range_end if pos < range_end
        range = range_begin...range_end
      end
      @ranges.insert(insert_at, range)
    end

    # Removes the lines of *range* from the set.
    def remove_range(range : Range) : Nil
      update
      range = LineRangeSet.normalize(range)
      index = lower_bound(range.begin)
      while index < @ranges.size && @ranges[index].begin <= range.end
        range_begin = @ranges[index].begin
        range_end = @ranges[index].end
        if range_begin < range.begin && range.end <= range_end
          @ranges.insert(index, range_begin...range.begin)
          index += 1
          range_begin = range.end
        end
        range_begin = range.end if range.includes?(range_begin)
        range_end = range.begin if range.includes?(range_end)
        if range_end <= range_begin
          @ranges.delete_at(index)
        else
          @ranges[index] = range_begin...range_end
          index += 1
        end
      end
    end

    # Returns the index of the first range ending at or after *line*.
    private def lower_bound(line : LineCount) : Int32
      (0...@ranges.size).bsearch { |i| @ranges.unsafe_fetch(i).end >= line } || @ranges.size
    end

    protected def self.normalize(range : Range) : Range(LineCount, LineCount)
      range_begin = LineCount.new(range.begin)
      range_end = LineCount.new(range.end)
      range_end += 1 unless range.excludes_end?
      range_begin...range_end
    end
  end
end
