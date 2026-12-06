module Calamus::Actions
  # Comments the lines of the selections with `Options::COMMENT_LINE`, or
  # uncomments them when every line with a non-blank character starts with
  # it. Kakoune `comment-line`; with *block*, comments each selection with
  # `Options::COMMENT_BLOCK_BEGIN` and `Options::COMMENT_BLOCK_END`, or
  # uncomments the selections already wrapped in them, Kakoune
  # `comment-block`.
  #
  # Line comments go at the leftmost first non-blank column of the lines,
  # followed by a space; uncommenting removes the token and one blank after
  # it. Lines without non-blank characters are commented only when no line
  # has one. Selections without non-blank characters get no block comment.
  # Raises `ActionError` when the options needed are empty.
  record ToggleComment < Action, block : Bool = false do
    def call(view : View) : Nil
      @block ? toggle_block(view) : toggle_lines(view)
    end

    private def toggle_lines(view : View) : Nil
      token = view[Options::COMMENT_LINE]
      raise ActionError.new("The 'comment_line' option is empty, could not comment the line") if token.empty?
      buffer = view.buffer
      rows = view.selections.flat_map { |sel| (sel.min.line.to_i..sel.max.line.to_i).to_a }.uniq!.sort!
      starts = rows.map { |row| ToggleComment.first_non_blank(buffer[row]) }
      filled = rows.each_index.select { |index| buffer[rows[index]].byte_at?(starts[index]) != '\n'.ord }.to_a
      filled = rows.each_index.to_a if filled.empty?
      ranges = [] of Range(Coord, Coord)
      if filled.all? { |index| buffer[rows[index]].byte_slice(starts[index]).starts_with?(token) }
        filled.each do |index|
          text = buffer[rows[index]]
          stop = starts[index] + token.bytesize
          stop += 1 if text.byte_at?(stop).in?(' '.ord, '\t'.ord)
          ranges << (Coord.new(rows[index], starts[index])...Coord.new(rows[index], stop))
        end
        buffer.replace(ranges, [] of String)
      else
        column = filled.min_of { |index| starts[index] }
        filled.each { |index| ranges << (Coord.new(rows[index], column)...Coord.new(rows[index], column)) }
        buffer.replace(ranges, {"#{token} "})
      end
    end

    private def toggle_block(view : View) : Nil
      opening = view[Options::COMMENT_BLOCK_BEGIN]
      closing = view[Options::COMMENT_BLOCK_END]
      if opening.empty? || closing.empty?
        raise ActionError.new("The 'comment_block' options are empty, could not comment the selection")
      end
      buffer = view.buffer
      ranges = view.selections.to_a.compact_map do |sel|
        range = sel.min...buffer.char_next(sel.max)
        buffer.string(range).blank? ? nil : range
      end
      return if ranges.empty?
      ranges.sort_by!(&.begin)
      edits = [] of Range(Coord, Coord)
      strings = [] of String
      wrapped = ranges.select { |range| wrapped?(buffer.string(range), opening, closing) }
      if wrapped.empty?
        ranges.each do |range|
          edits << (range.begin...range.begin) << (range.end...range.end)
          strings << opening << closing
        end
      else
        wrapped.each do |range|
          text = buffer.string(range)
          stop = buffer.advance(range.begin, text.rstrip('\n').bytesize)
          edits << (range.begin...buffer.advance(range.begin, opening.bytesize))
          edits << (buffer.advance(stop, -closing.bytesize)...stop)
          strings << "" << ""
        end
      end
      buffer.replace(disjoint(edits, strings), strings)
    end

    private def wrapped?(text : String, opening : String, closing : String) : Bool
      body = text.rstrip('\n')
      body.bytesize >= opening.bytesize + closing.bytesize && body.starts_with?(opening) && body.ends_with?(closing)
    end

    private def disjoint(edits : Array(Range(Coord, Coord)), strings : Array(String)) : Array(Range(Coord, Coord))
      # Drops each pair of edits overlapping an earlier one, with its strings.
      kept = [] of Range(Coord, Coord)
      kept_strings = [] of String
      edits.each_slice(2).with_index do |pair, index|
        next if (last = kept.last?) && pair[0].begin < last.end
        kept.concat(pair)
        kept_strings << strings[index * 2] << strings[index * 2 + 1]
      end
      strings.replace(kept_strings)
      kept
    end

    protected def self.first_non_blank(text : String) : Int32
      index = 0
      while index < text.bytesize && text.byte_at(index).in?(' '.ord, '\t'.ord)
        index += 1
      end
      index
    end
  end
end
