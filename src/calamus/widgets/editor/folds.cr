require "texteditutil"
require "texteditutil/syntax"

module Calamus::Widgets
  class Editor
    # :nodoc:
    # The folds of a buffer, by the line each starts at, and which of them are closed.
    class Folds
      # The line behind the last one of each fold.
      @stops = {} of Int32 => Int32
      @closed = Set(Int32).new
      @hidden : Array(Range(Int32, Int32))?
      @key : {Int32, UInt64, Bool}?
      @timestamp : Int32

      # Whether the buffer has a syntax to take folds from.
      getter? available : Bool = false

      def initialize(@buffer : TextEditUtil::Buffer)
        @timestamp = @buffer.timestamp.to_i
      end

      # Follows the edits since the last call. While *typing*, the known folds only move along, so that text that
      # does not parse yet opens none of them.
      def update(*, typing : Bool) : Nil
        follow_edits
        return if typing && @key

        syntax = @buffer.syntax
        return clear unless syntax
        @available = true
        key = {@timestamp, syntax.object_id, syntax.current?}
        return if key == @key
        @key = key
        read(syntax)
      rescue TreeSitter::Error
        clear
      end

      def empty? : Bool
        @stops.empty?
      end

      # Returns the lines of the fold that starts at *line*.
      def at?(line : Int32) : Range(Int32, Int32)?
        @stops[line]?.try { |stop| line...stop }
      end

      # Returns the first line of the innermost open fold around *line*.
      def around(line : Int32) : Int32?
        found = nil
        @stops.each do |first, stop|
          found = first if first <= line < stop && !closed?(first) && (found.nil? || first > found)
        end
        found
      end

      def closed?(line : Int32) : Bool
        @closed.includes?(line)
      end

      def close(line : Int32) : Nil
        @hidden = nil if @stops.has_key?(line) && @closed.add?(line)
      end

      def open(line : Int32) : Nil
        @hidden = nil if @closed.delete(line)
      end

      def close_all : Nil
        @closed.concat(@stops.keys)
        @hidden = nil
      end

      def open_all : Nil
        @closed.clear
        @hidden = nil
      end

      # Opens the folds that hide *line*.
      def reveal(line : Int32) : Nil
        @closed.select { |first| first < line < @stops[first] }.each { |first| open(first) }
      end

      # Returns the lines the closed folds hide, the same array until they change.
      def hidden : Array(Range(Int32, Int32))
        @hidden ||= @closed.map { |first| (first + 1)...@stops[first] }
      end

      private def clear : Nil
        @available = false
        @key = nil
        @stops.clear
        open_all
      end

      private def read(syntax : TextEditUtil::Syntax) : Nil
        count = @buffer.line_count.to_i
        @stops.clear
        # Of the folds that start at one line the outermost comes first.
        syntax.folds.each do |fold|
          first, stop = fold.begin.to_i, Math.min(fold.end.to_i, count)
          @stops[first] ||= stop if stop > first + 1
        end
        @closed.select! { |first| @stops.has_key?(first) }
        @hidden = nil
      end

      private def follow_edits : Nil
        timestamp = @buffer.timestamp.to_i
        return if timestamp == @timestamp
        changes = @stops.empty? ? [] of TextEditUtil::LineModification : @buffer.line_modifications(@timestamp)
        @timestamp = timestamp
        return if changes.empty?

        stops = {} of Int32 => Int32
        closed = Set(Int32).new
        @stops.each do |first, stop|
          from, to = moved(first, changes), moved(stop - 1, changes)
          next unless from && to && to > from
          stops[from] ||= to + 1
          closed << from if closed?(first)
        end
        @stops, @closed, @hidden = stops, closed, nil
      end

      # Returns where *changes* moved *line* to, or nil when they removed it.
      private def moved(line : Int32, changes : Array(TextEditUtil::LineModification)) : Int32?
        index = changes.bsearch_index { |change| change.old_line.to_i > line } || changes.size
        return line if index == 0

        change = changes[index - 1]
        offset = line - change.old_line.to_i
        return line + change.diff.to_i if offset >= change.num_removed.to_i
        added = change.num_added.to_i
        change.new_line.to_i + Math.min(offset, added - 1) if added > 0
      end
    end
  end
end
