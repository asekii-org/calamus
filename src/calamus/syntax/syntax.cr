module Calamus
  module Options
    # The tree-sitter language of the buffer's text, such as `"json"`, or
    # `nil` for none. `Buffer#syntax` loads it with `SyntaxLanguage.[]?`.
    FILETYPE = Option(String?).new("filetype", nil)

    # How long `Buffer#syntax` parses before giving up and keeping the
    # previous trees, or `nil` to always parse to the end.
    PARSE_TIMEOUT = Option(Time::Span?).new("parse_timeout", 500.milliseconds)
  end

  # Fired in a buffer when `Buffer#syntax` parsed its text: the syntax of
  # *lines* (sorted, disjoint, exclusive ranges) may have changed.
  record SyntaxUpdate, buffer : Buffer, lines : Array(Range(LineCount, LineCount))

  # Fired in a buffer when `Buffer#syntax` found that `Options::FILETYPE`
  # names another language: *language* is the new one, or `nil` when the
  # buffer has no syntax anymore.
  record LanguageChange, buffer : Buffer, language : SyntaxLanguage?

  # A syntax tree of one language and the trees injected into it, such as
  # a regex in a string or code in a Markdown fence.
  class SyntaxLayer
    getter language : SyntaxLanguage
    getter tree : SyntaxTree

    # Returns the parts of the buffer the layer parsed (sorted, disjoint,
    # exclusive ranges), or an empty array for the whole buffer.
    getter ranges : Array(Range(Coord, Coord))

    # Returns the layers injected into this one, in text order.
    getter layers : Array(SyntaxLayer)

    # Returns how many layers this one is injected into: `0` for the root.
    getter depth : Int32

    protected def initialize(@language : SyntaxLanguage, @tree : SyntaxTree,
                             @ranges : Array(Range(Coord, Coord)), @layers : Array(SyntaxLayer), @depth : Int32)
    end

    # Returns whether the layer parsed the text from *from* to *to*
    # (exclusive), or the character at *from* when they are equal.
    def includes?(from : Coord, to : Coord = from) : Bool
      @ranges.empty? || @ranges.any? { |range| range.begin <= from && from < range.end && to <= range.end }
    end

    # Yields this layer, then the layers injected into it, depth first.
    def each_layer(& : SyntaxLayer ->) : Nil
      stack = [self]
      while layer = stack.pop?
        yield layer
        layer.layers.reverse_each { |nested| stack << nested }
      end
    end

    # Returns the deepest layer from this one that parsed the text from
    # *from* to *to* (exclusive), or `nil` when this layer did not.
    def layer(from : Coord, to : Coord = from) : SyntaxLayer?
      return unless includes?(from, to)
      @layers.each do |layer|
        if found = layer.layer(from, to)
          return found
        end
      end
      self
    end

    # Returns the lines *ranges* touch.
    protected def self.lines(ranges : Array(Range(Coord, Coord))) : Array(Range(LineCount, LineCount))
      ranges.map do |range|
        last = range.end.column.zero? ? range.end.line : range.end.line + 1
        range.begin.line...last.clamp(range.begin.line + 1..)
      end
    end

    # A copy moved to the buffer's current text without parsing.
    protected def edited : SyntaxLayer
      return self if @tree.current?
      ranges = @ranges.dup
      @tree.buffer.update_ranges(ranges, @tree.timestamp)
      SyntaxLayer.new(@language, @tree.edited, ranges, @layers.map(&.edited), @depth)
    end
  end

  # The syntax of a buffer: its tree in the language `Options::FILETYPE`
  # names, with the languages injected into it.
  #
  # Get it with `Buffer#syntax`, which parses the edits made since the last
  # call first: a `Syntax` kept across edits describes the text of the last
  # `Buffer#syntax` call.
  #
  # ```
  # buffer[Calamus::Options::FILETYPE] = "json"
  # if syntax = buffer.syntax
  #   syntax.node(Calamus::Coord.new(0, 2)).try &.type # => "number"
  # end
  # ```
  class Syntax
    getter buffer : Buffer
    getter language : SyntaxLanguage

    # Returns the tree of the buffer and the layers injected into it, or
    # `nil` before a parse first finished in time.
    getter root : SyntaxLayer?

    private MAX_DEPTH = 8

    private class Timeout < Exception
    end

    @parser : SyntaxParser
    @parsed_at = -1
    @timed_out_at = -1

    protected def initialize(@buffer : Buffer, @language : SyntaxLanguage)
      @parser = SyntaxParser.new(@language.grammar)
    end

    # Returns the tree of the root layer, or `nil` before a parse first
    # finished in time.
    def tree : SyntaxTree?
      @root.try &.tree
    end

    # Returns whether the trees describe the buffer's current text. They
    # do not after a parse ran out of `Options::PARSE_TIMEOUT`: they then
    # follow the edits without parsing them.
    def current? : Bool
      @parsed_at == @buffer.timestamp
    end

    # Yields each layer, depth first from the root.
    def each_layer(& : SyntaxLayer ->) : Nil
      @root.try &.each_layer { |layer| yield layer }
    end

    # Returns the deepest layer that parsed the text from *from* to *to*
    # (exclusive), or the character at *from* when they are equal.
    def layer(from : Coord, to : Coord = from) : SyntaxLayer?
      @root.try &.layer(from, to)
    end

    # Returns the smallest node holding the text from *from* to *to*
    # (exclusive) in the deepest layer that parsed it, the smallest named
    # one with *named*. With *to* equal to *from* the node holds the
    # character at *from*.
    def node(from : Coord, to : Coord = from, *, named : Bool = false) : SyntaxNode?
      layer(from, to).try &.tree.node(from, to, named: named)
    end

    # Parses the edits made since the last parse and returns the lines
    # whose syntax may have changed, or `nil` when nothing was parsed.
    #
    # A parse that runs out of *timeout* keeps the previous trees, moved to
    # the current text, and is not tried again until the buffer changes.
    protected def update(timeout : Time::Span?) : Array(Range(LineCount, LineCount))?
      return if current? || (timeout && @timed_out_at == @buffer.timestamp)
      deadline = timeout.try { |span| Time.instant + span }
      old = @root
      changed = [] of Range(LineCount, LineCount)
      begin
        root = build(@language, nil, [] of Range(Coord, Coord), old, 0, deadline, changed)
      rescue Timeout
        @timed_out_at = @buffer.timestamp
        self.root = old.try &.edited
        return
      end
      changed = [LineCount.zero...@buffer.line_count] if old && @parsed_at != old.tree.timestamp
      self.root = root
      @parsed_at = @buffer.timestamp
      lines = SyntaxParser.merge_lines(changed)
      forget_highlights(lines)
      lines
    end

    # Sets the trees and forgets what was computed from the previous ones.
    private def root=(@root : SyntaxLayer?) : SyntaxLayer?
      @indenters.clear
      @locals.clear
      @text_objects.clear
      @folds = nil
      @root
    end

    private def build(language : SyntaxLanguage, parent : SyntaxLanguage?, ranges : Array(Range(Coord, Coord)),
                      old : SyntaxLayer?, depth : Int32, deadline : Time::Instant?,
                      changed : Array(Range(LineCount, LineCount))) : SyntaxLayer
      @parser.language = language.grammar
      old_tree = old.try &.tree
      tree = @parser.parse(@buffer, old_tree, ranges: ranges.empty? ? nil : ranges, timeout: remaining(deadline)) || raise Timeout.new
      if old_tree || depth.zero?
        changed.concat(tree.changed_lines)
      else
        changed.concat(SyntaxLayer.lines(ranges))
      end
      layers = depth < MAX_DEPTH ? inject(language, parent, ranges, tree, old, depth, deadline, changed) : [] of SyntaxLayer
      SyntaxLayer.new(language, tree, ranges, layers, depth)
    end

    # Parses the injections of *tree*, the layer of *language* inside
    # *parent* parsing *ranges*, reusing the trees of *old*'s layers of the
    # same language in order.
    private def inject(language : SyntaxLanguage, parent : SyntaxLanguage?, ranges : Array(Range(Coord, Coord)),
                       tree : SyntaxTree, old : SyntaxLayer?, depth : Int32, deadline : Time::Instant?,
                       changed : Array(Range(LineCount, LineCount))) : Array(SyntaxLayer)
      reusable = old.try(&.layers.group_by(&.language)) || {} of SyntaxLanguage => Array(SyntaxLayer)
      layers = [] of SyntaxLayer
      if query = language.query(:injections)
        injections(query, language, parent, tree).each do |(injected, injected_ranges)|
          next if injected.same?(language) && injected_ranges == ranges
          previous = reusable[injected]?.try &.shift?
          layers << build(injected, language, injected_ranges, previous, depth + 1, deadline, changed)
        end
      end
      reusable.each_value(&.each { |layer| changed.concat(SyntaxLayer.lines(layer.edited.ranges)) })
      layers
    end

    # The languages *query* of *language* (injected into *parent*) injects
    # into *tree* and the ranges they parse.
    private def injections(query : LanguageQuery, language : SyntaxLanguage, parent : SyntaxLanguage?,
                           tree : SyntaxTree) : Array({SyntaxLanguage, Array(Range(Coord, Coord))})
      result = [] of {SyntaxLanguage, Array(Range(Coord, Coord))}
      combined = {} of {Int32, SyntaxLanguage} => Array(Range(Coord, Coord))
      query.each_match(tree.root) do |match|
        content = match.nodes("injection.content")
        next if content.empty?
        injected = if query.property?(match.pattern, "injection.self")
                     language
                   elsif query.property?(match.pattern, "injection.parent")
                     parent || language
                   else
                     name = query.property(match.pattern, "injection.language") || match["injection.language"].try(&.text) || next
                     SyntaxLanguage.for_injection(name) || next
                   end
        include_children = query.property?(match.pattern, "injection.include-children")
        offset = offset(query, match.pattern)
        ranges = content.flat_map { |node| content_ranges(node, include_children, offset) }
        if query.property?(match.pattern, "injection.combined")
          if list = combined[{match.pattern, injected}]?
            list.concat(ranges)
          else
            combined[{match.pattern, injected}] = ranges
            result << {injected, ranges}
          end
        else
          result << {injected, ranges}
        end
      end
      result.each { |(_, ranges)| ranges.sort_by!(&.begin) }
      result.reject! { |(_, ranges)| ranges.empty? }
      result
    end

    # The row and column deltas of *pattern*'s `(#offset!
    # @injection.content start_row start_column end_row end_column)`, `nil`
    # without one.
    private def offset(query : LanguageQuery, pattern : Int32) : {Int32, Int32, Int32, Int32}?
      query.query.directives(pattern).each do |directive|
        next unless directive.name == "offset!" && directive.captures.first?.try { |name| query.name(name) } == "injection.content"
        values = directive.values.compact_map(&.to_i?)
        return {values[0], values[1], values[2], values[3]} if values.size == 4
      end
    end

    # The text of *node*, moved by *offset*, without its children unless
    # *include_children*.
    private def content_ranges(node : SyntaxNode, include_children : Bool,
                               offset : {Int32, Int32, Int32, Int32}?) : Array(Range(Coord, Coord))
      low = node.begin
      high = node.end
      if offset
        low = shift(low, offset[0], offset[1])
        high = shift(high, offset[2], offset[3])
      end
      ranges = [] of Range(Coord, Coord)
      if include_children
        ranges << (low...high) if low < high
        return ranges
      end
      start = low
      node.children.each do |child|
        child_begin = child.begin.clamp(start, Math.max(start, high))
        ranges << (start...child_begin) if start < child_begin
        start = child.end if child.end > start
      end
      ranges << (start...high) if start < high
      ranges
    end

    # Returns *coord* moved by *rows* lines and *columns* bytes, kept inside
    # the buffer.
    private def shift(coord : Coord, rows : Int32, columns : Int32) : Coord
      line = (coord.line.to_i + rows).clamp(0, @buffer.line_count.to_i - 1)
      column = (coord.column.to_i + columns).clamp(0, @buffer[LineCount.new(line)].bytesize)
      Coord.new(line, column)
    end

    private def remaining(deadline : Time::Instant?) : Time::Span?
      return unless deadline
      left = deadline - Time.instant
      raise Timeout.new unless left.positive?
      left
    end
  end

  class Buffer
    @syntax : Syntax? = nil

    # Returns the syntax of the text in the language `Options::FILETYPE`
    # names, parsing the edits made since the last call first, or `nil`
    # when the option is unset or names a language without an installed
    # grammar.
    #
    # Fires `LanguageChange` when the language differs from the last call's
    # and `SyntaxUpdate` when it parsed. Raises `TreeSitter::QueryError`
    # when an injections query does not compile, and `HookError` after the
    # parse when a handler raised.
    def syntax : Syntax?
      language = self[Options::FILETYPE].try { |name| SyntaxLanguage[name]? }
      unless language == @syntax.try(&.language)
        @syntax = language.try { |found| Syntax.new(self, found) }
        hooks.run(LanguageChange.new(self, language))
      end
      syntax = @syntax || return
      if lines = syntax.update(self[Options::PARSE_TIMEOUT])
        hooks.run(SyntaxUpdate.new(self, lines)) unless lines.empty?
      end
      syntax
    end
  end
end
