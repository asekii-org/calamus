module Calamus
  # The completions of one insertion in a view, ported from Kakoune's
  # InsertCompleter. The candidates are followed by the original text, so
  # cycling through them comes back to what was typed.
  private class InsertCompleter
    getter completion : Completion? = nil
    getter? autocomplete : Bool

    @explicit : Completer? = nil
    @enabled = true
    @current = -1
    @original = ""
    @timestamp = 0
    @inserted = [] of Range(Coord, Coord)

    def initialize(@view : View)
      @autocomplete = view[Options::AUTOCOMPLETE]
    end

    # Returns the index of the selected candidate, or `nil` when the
    # original text is in place.
    def selected : Int32?
      return unless completion = @completion
      @current if 0 <= @current < completion.candidates.size
    end

    # Recomputes the completions, trying the explicit completer first and
    # the configured ones only when *allow_implicit*.
    def update(allow_implicit : Bool = @autocomplete) : Nil
      @enabled = allow_implicit
      if (explicit = @explicit) && try_complete(explicit)
        return
      end
      reset
      setup
    end

    def explicit(completer : Completer) : Nil
      try_complete(completer)
      @explicit = completer
    end

    def toggle_autocomplete : Nil
      @autocomplete = !@autocomplete
      reset
    end

    # Keeps the selected candidate and drops the completions.
    def try_accept : Nil
      reset if selected
    end

    # Replaces the completed text at each cursor with the candidate *index*
    # after the selected one when *relative*, and returns the insert
    # actions that make the same edit.
    def select(index : Int32, relative : Bool) : Array(Action)
      @enabled = true
      actions = [] of Action
      return actions unless completion = setup

      candidates = completion.candidates
      @current = (relative ? @current + index : index) % (candidates.size + 1)
      text = @current < candidates.size ? candidates[@current].text : @original

      buffer = @view.buffer
      list = @view.selections
      cursor = list.main.cursor
      range = completion.range
      prefix_bytes = Math.max(buffer.distance(range.begin, cursor).to_i, 0)
      suffix_bytes = Math.max(buffer.distance(cursor, range.end).to_i, 0)
      prefix_chars = buffer.string(buffer.advance(cursor, -prefix_bytes)...cursor).size
      suffix_chars = buffer.string(cursor...buffer.advance(cursor, suffix_bytes)).size
      ref = buffer.string(range)

      ranges = [] of Range(Coord, Coord)
      buffer_end = buffer.end_coord
      list.each do |sel|
        pos = sel.cursor
        next if pos.column.to_i < prefix_bytes
        stop = buffer.advance(pos, suffix_bytes)
        next if stop == buffer_end
        start = buffer.advance(pos, -prefix_bytes)
        next if (last = ranges.last?) && start < last.end
        next unless buffer.distance(start, buffer_end) >= ref.bytesize
        next unless buffer.string(start...buffer.advance(start, ref.bytesize)) == ref
        ranges << (start...stop)
      end
      buffer.replace(ranges, {text})
      list.update

      cursor = list.main.cursor
      @completion = completion.copy_with(range: buffer.advance(cursor, -text.bytesize)...cursor)
      @timestamp = buffer.timestamp
      @inserted = ranges

      prefix_chars.times { actions << Actions::EraseBefore.new }
      suffix_chars.times { actions << Actions::EraseAfter.new }
      actions << Actions::Type.new(text) unless text.empty?
      actions
    end

    # Drops the completions, firing `InsertCompletionHide` when there were
    # any or an explicit completer was waiting.
    def reset : Nil
      return unless @explicit || @completion
      ranges = [] of Selection
      if selected
        buffer = @view.buffer
        inserted = @inserted.dup
        buffer.update_ranges(inserted, @timestamp)
        inserted.each do |range|
          ranges << Selection.new(range.begin, buffer.char_prev(range.end)) unless range.begin == range.end
        end
      end
      @explicit = nil
      @completion = nil
      @current = -1
      @inserted = [] of Range(Coord, Coord)
      @view.run_hooks(InsertCompletionHide.new(@view, ranges))
    end

    # Returns the completions, computing them with the configured
    # completers when there are none or the buffer changed since.
    private def setup : Completion?
      return unless @enabled
      if completion = @completion
        return completion if @timestamp == @view.buffer.timestamp
        reset
      end
      @view[Options::COMPLETERS].each do |completer|
        return @completion if try_complete(completer)
      end
      nil
    end

    private def try_complete(completer : Completer) : Bool
      reset
      completion = completer.complete(@view)
      return false unless completion && !completion.candidates.empty?
      buffer = @view.buffer
      @completion = completion
      @timestamp = buffer.timestamp
      @original = buffer.string(completion.range)
      @current = completion.candidates.size
      @view.run_hooks(InsertCompletionShow.new(@view))
      true
    end
  end
end
