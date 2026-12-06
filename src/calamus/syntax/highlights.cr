module Calamus
  # A run of text, *range* (exclusive), shown as the highlight capture
  # *name*, such as `"keyword"` or `"string.escape"`.
  record Highlight, range : Range(Coord, Coord), name : String

  class Syntax
    # A capture of a highlights query, ordered by which one shows: the
    # greater one wins where captures overlap.
    private record Span, begin : Coord, end : Coord, name : String, priority : Int32, depth : Int32, order : Int32 do
      include Comparable(Span)

      def <=>(other : Span) : Int32
        cmp = priority <=> other.priority
        cmp = depth <=> other.depth if cmp.zero?
        cmp = self.begin <=> other.begin if cmp.zero?
        cmp = other.end <=> self.end if cmp.zero?
        cmp = order <=> other.order if cmp.zero?
        cmp
      end
    end

    @highlights = [] of Array(Highlight)?
    @highlights_at = -1

    # Returns the highlights of the text of *lines*, sorted and disjoint,
    # with adjacent runs of one name joined; text without a capture has
    # none. Each run lies in one line, its end at most at the start of the
    # next line. *lines* is clamped to the buffer.
    #
    # Where captures overlap the one shown is that of the higher `#set!
    # priority` (nvim queries; a `(#set! @capture priority N)` applies to
    # that capture only), then that of the deeper injected layer,
    # then the innermost node, then for one node the later pattern of an
    # nvim query or the earlier pattern of a Helix one. Results are cached
    # per line until the line or its syntax changes. A pattern with
    # `(#is? local)` or `(#is-not? local)` captures only nodes that are, or
    # are not, local according to the locals query: a definition or a
    # reference resolving to one. Raises `TreeSitter::QueryError` when a
    # highlights or locals query does not compile.
    def highlights(lines : Range) : Array(Highlight)
      follow_edits
      range = LineRangeSet.normalize(lines)
      first = range.begin.to_i.clamp(0, @buffer.line_count.to_i)
      last = range.end.to_i.clamp(first, @buffer.line_count.to_i)
      result = [] of Highlight
      line = first
      while line < last
        if cached = @highlights[line]
          append(result, cached, line)
          line += 1
          next
        end
        stop = line + 1
        while stop < last && @highlights[stop].nil?
          stop += 1
        end
        compute(line, stop)
        (line...stop).each { |computed| append(result, @highlights[computed].not_nil!, computed) }
        line = stop
      end
      result
    end

    # Appends the cached runs of *line* to *result*, moving them to *line*
    # when edits moved the line since they were computed.
    private def append(result : Array(Highlight), cached : Array(Highlight), line : Int32) : Nil
      first = cached.first? || return
      offset = LineCount.new(line) - first.range.begin.line
      if offset.zero?
        result.concat(cached)
      else
        moved = cached.map { |run| Highlight.new(move(run.range.begin, offset)...move(run.range.end, offset), run.name) }
        @highlights[line] = moved
        result.concat(moved)
      end
    end

    private def move(coord : Coord, offset : LineCount) : Coord
      Coord.new(coord.line + offset, coord.column)
    end

    # Forgets the cached highlights of *lines*, after following the edits.
    protected def forget_highlights(lines : Array(Range(LineCount, LineCount))) : Nil
      follow_edits
      lines.each do |range|
        (range.begin.to_i...Math.min(range.end.to_i, @highlights.size)).each { |line| @highlights[line] = nil }
      end
    end

    # Moves the cache to the current text: edited lines lose their
    # highlights.
    private def follow_edits : Nil
      return if @highlights_at == @buffer.timestamp
      if @highlights_at < 0
        @highlights = Array(Array(Highlight)?).new(@buffer.line_count.to_i, nil)
      else
        @buffer.line_modifications(@highlights_at).each do |modification|
          added = Array(Array(Highlight)?).new(modification.num_added.to_i, nil)
          @highlights[modification.new_line.to_i, modification.num_removed.to_i] = added
        end
      end
      @highlights_at = @buffer.timestamp
    end

    # Computes and caches the highlights of lines *first* to *stop*
    # (exclusive).
    private def compute(first : Int32, stop : Int32) : Nil
      from = Coord.new(first)
      to = Coord.new(stop)
      spans = [] of Span
      each_layer do |layer|
        query = layer.language.query(:highlights) || next
        query.query.each_capture(layer.tree.root, first...stop) do |capture|
          name = query.name(capture.name) || next
          next unless local_tests_pass?(layer, query, capture)
          priority, order = query.rank(capture.pattern, capture.name)
          node = capture.node
          clip(layer, node.begin.clamp(from, to), node.end.clamp(from, to)) do |span_begin, span_end|
            spans << Span.new(span_begin, span_end, name, priority, layer.depth, order) if span_begin < span_end
          end
        end
      end
      paint(spans, first, stop)
    end

    # Returns whether *capture* passes its pattern's `(#is? local)` and
    # `(#is-not? local)` tests, reading the layer's locals only for patterns
    # that have one.
    private def local_tests_pass?(layer : SyntaxLayer, query : LanguageQuery, capture : SyntaxCapture) : Bool
      query.query.property_predicates(capture.pattern).all? do |test|
        next true unless test.key == "local" && test.capture.in?(nil, capture.name)
        local = locals(layer).try(&.local?(capture.node)) || false
        test.positive == local
      end
    end

    # Yields the parts of *from*...*to* inside the ranges *layer* parsed.
    private def clip(layer : SyntaxLayer, from : Coord, to : Coord, & : Coord, Coord ->) : Nil
      return yield from, to if layer.ranges.empty?
      layer.ranges.each do |range|
        break if range.begin >= to
        yield Math.max(from, range.begin), Math.min(to, range.end) if range.end > from
      end
    end

    # Resolves overlapping *spans* and caches the runs of each line.
    private def paint(spans : Array(Span), first : Int32, stop : Int32) : Nil
      (first...stop).each { |line| @highlights[line] = [] of Highlight }
      return if spans.empty?
      boundaries = Array(Coord).new(spans.size * 2 + stop - first)
      spans.each { |span| boundaries << span.begin << span.end }
      (first + 1...stop).each { |line| boundaries << Coord.new(line) }
      boundaries.uniq!.sort!
      spans.sort_by!(&.begin)
      active = [] of Span
      next_span = 0
      boundaries.each_cons_pair do |segment_begin, segment_end|
        active.reject! { |span| span.end <= segment_begin }
        while next_span < spans.size && spans[next_span].begin <= segment_begin
          active << spans[next_span] if spans[next_span].end > segment_begin
          next_span += 1
        end
        winner = active.max? || next
        line = @highlights[segment_begin.line.to_i].not_nil!
        last = line.last?
        if last && last.name == winner.name && last.range.end == segment_begin
          line[-1] = Highlight.new(last.range.begin...segment_end, winner.name)
        else
          line << Highlight.new(segment_begin...segment_end, winner.name)
        end
      end
    end
  end
end
