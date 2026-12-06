module Calamus
  # :nodoc:
  # Port of Kakoune's regex engine (regex_vm.hh, regex_vm.cc): `Parser` builds
  # a `ParsedRegex` tree, `Compiler` turns it into a `Program` and `VM` runs
  # the program over any byte iterator, so patterns match strings and buffer
  # lines alike.
  module RegexEngine
    @[Flags]
    enum CharacterType : UInt8
      Whitespace
      HorizontalWhitespace
      Word
      Digit
      NotWhitespace
      NotHorizontalWhitespace
      NotWord
      NotDigit
    end

    # Kakoune's is_ctype: true when any requested class or negated class holds.
    def self.ctype?(ctype : CharacterType, cp : Char) : Bool
      ctype_check?(ctype, CharacterType::Word, CharacterType::NotWord, Unicode.word?(cp)) ||
        ctype_check?(ctype, CharacterType::Whitespace, CharacterType::NotWhitespace, Unicode.blank?(cp)) ||
        ctype_check?(ctype, CharacterType::HorizontalWhitespace, CharacterType::NotHorizontalWhitespace,
          Unicode.horizontal_blank?(cp)) ||
        ctype_check?(ctype, CharacterType::Digit, CharacterType::NotDigit, '0' <= cp <= '9')
    end

    private def self.ctype_check?(ctype : CharacterType, bit : CharacterType, not_bit : CharacterType, value : Bool) : Bool
      ctype.value & (bit | not_bit).value != 0 && value == ctype.includes?(bit)
    end

    def self.to_lower(cp : Int32) : Int32
      Unicode.to_lower(cp.unsafe_chr).ord
    end

    def self.to_upper(cp : Int32) : Int32
      Unicode.to_upper(cp.unsafe_chr).ord
    end

    record CharacterRange, min : Int32, max : Int32

    # Ranges are sorted and merged; with *ignore_case* they are lowercase.
    record CharacterClass, ranges : Array(CharacterRange), ctypes : CharacterType, negative : Bool,
      ignore_case : Bool do
      def matches?(cp : Char) : Bool
        cp = Unicode.to_lower(cp) if ignore_case
        code = cp.ord
        ranges.each do |range|
          break if code < range.min
          return !negative if code <= range.max
        end
        (ctypes != CharacterType::None && RegexEngine.ctype?(ctypes, cp)) != negative
      end
    end

    enum NodeOp : UInt8
      Literal
      AnyChar
      AnyCharExceptNewLine
      CharClass
      CharType
      Sequence
      Alternation
      LineStart
      LineEnd
      WordBoundary
      NotWordBoundary
      SubjectBegin
      SubjectEnd
      ResetStart
      LookAhead
      NegativeLookAhead
      LookBehind
      NegativeLookBehind
    end

    record Quantifier, min : Int32 = 1, max : Int32 = 1, greedy : Bool = true do
      INFINITE = Int16::MAX.to_i32

      def allows_none? : Bool
        min == 0
      end

      def allows_infinite_repeat? : Bool
        max == INFINITE
      end
    end

    # *value* is the codepoint of a literal, the capture index of an
    # alternation (-1 when it does not capture), the index of a character
    # class or the bits of a character type. Children follow their parent;
    # *children_end* is the index after the last descendant.
    record Node, op : NodeOp, ignore_case : Bool, children_end : Int32, value : Int32 = -1,
      quantifier : Quantifier = Quantifier.new

    record NamedCapture, name : String, index : Int32

    class ParsedRegex
      getter nodes = [] of Node
      getter character_classes = [] of CharacterClass
      getter named_captures = [] of NamedCapture
      property capture_count = 1

      # Returns the children of the node at *index*, last first when not *forward*.
      def children(index : Int32, forward : Bool = true) : Array(Int32)
        result = [] of Int32
        child = index + 1
        stop = nodes[index].children_end
        while child != stop
          result << child
          child = nodes[child].children_end
        end
        result.reverse! unless forward
        result
      end
    end

    class Parser
      @[Flags]
      private enum Flags
        IgnoreCase
        DotMatchesNewLine
      end

      private MAX_NODES    = Int16::MAX.to_i32
      private MAX_REPEAT   = 1000
      private SYNTAX       = "^$\\.*+?()[]{}|"
      private CLASS_SYNTAX = "^$\\.*+?()[]{}|-"
      private UNEXPECTED   = "^$.*+?[]{}"

      private CLASS_ESCAPES = {
        'd' => CharacterType::Digit,
        'D' => CharacterType::NotDigit,
        'w' => CharacterType::Word,
        'W' => CharacterType::NotWord,
        's' => CharacterType::Whitespace,
        'S' => CharacterType::NotWhitespace,
        'h' => CharacterType::HorizontalWhitespace,
        'H' => CharacterType::NotHorizontalWhitespace,
      }

      private CONTROL_ESCAPES = {'f' => '\f', 'n' => '\n', 'r' => '\r', 't' => '\t', 'v' => '\v'}

      @flags = Flags::DotMatchesNewLine
      @parsed = ParsedRegex.new
      @pos = 0
      @bytes : Bytes

      def self.parse(source : String) : ParsedRegex
        new(source).parse
      end

      private def initialize(@source : String)
        @bytes = @source.to_slice
      end

      protected def parse : ParsedRegex
        disjunction(0)
        # Kakoune silently ignores everything after an unmatched ')'.
        parse_error("unexpected ')'") unless at_end?
        @parsed
      end

      private def disjunction(capture : Int32 = -1) : Int32
        index = add_node(NodeOp::Alternation, capture)
        loop do
          alternative(NodeOp::Sequence)
          break if at_end? || peek != '|'
          advance
        end
        close_node(index)
        index
      end

      private def alternative(op : NodeOp) : Int32
        index = add_node(op)
        while term
        end
        close_node(index)
        index
      end

      private def term : Int32?
        while modifiers
        end
        if node = assertion
          return node
        end
        if node = atom
          quantifier = read_quantifier
          @parsed.nodes[node] = @parsed.nodes[node].copy_with(quantifier: quantifier)
          return node
        end
        nil
      end

      private def modifiers : Bool
        it = @pos
        return false if @bytes.size - it < 4 || @bytes[it] != '('.ord || @bytes[it + 1] != '?'.ord
        it += 2
        while it < @bytes.size
          c = @bytes[it].unsafe_chr
          it += 1
          case c
          when 'i' then @flags |= Flags::IgnoreCase
          when 'I' then @flags &= ~Flags::IgnoreCase
          when 's' then @flags |= Flags::DotMatchesNewLine
          when 'S' then @flags &= ~Flags::DotMatchesNewLine
          when ')'
            @pos = it
            return true
          else
            return false
          end
        end
        false
      end

      private def assertion : Int32?
        return nil if at_end?
        case peek
        when '^'
          advance
          add_node(NodeOp::LineStart)
        when '$'
          advance
          add_node(NodeOp::LineEnd)
        when '\\'
          return nil if @pos + 1 == @bytes.size
          op = case codepoint_at(@pos + 1)
               when 'b' then NodeOp::WordBoundary
               when 'B' then NodeOp::NotWordBoundary
               when 'A' then NodeOp::SubjectBegin
               when 'z' then NodeOp::SubjectEnd
               when 'K' then NodeOp::ResetStart
               end
          return nil unless op
          @pos += 2
          add_node(op)
        when '('
          lookaround
        end
      end

      private def lookaround : Int32?
        it = @pos + 1
        return nil if @bytes.size - it <= 2 || @bytes[it] != '?'.ord
        it += 1
        op = case @bytes[it].unsafe_chr
             when '=' then NodeOp::LookAhead
             when '!' then NodeOp::NegativeLookAhead
             when '<'
               it += 1
               case @bytes[it].unsafe_chr
               when '=' then NodeOp::LookBehind
               when '!' then NodeOp::NegativeLookBehind
               end
             end
        return nil unless op
        @pos = it + 1
        node = alternative(op)
        end_pos = @pos
        if at_end? || next_char != ')'
          alternation = end_pos != @bytes.size && @bytes[end_pos] == '|'.ord
          parse_error(alternation ? "Alternations cannot be used in lookarounds" : "unclosed parenthesis")
        end
        validate_lookaround(node)
        node
      end

      private def atom : Int32?
        return nil if at_end?
        cp = peek
        case cp
        when '.'
          advance
          add_node(@flags.dot_matches_new_line? ? NodeOp::AnyChar : NodeOp::AnyCharExceptNewLine)
        when '('
          group
        when '\\'
          advance
          atom_escape
        when '['
          advance
          character_class
        when '|', ')'
          nil
        else
          if UNEXPECTED.includes?(cp) || 0xF0000 <= cp.ord <= 0xFFFFF
            parse_error("unexpected '#{cp}'")
          end
          advance
          add_node(NodeOp::Literal, cp.ord)
        end
      end

      private def group : Int32
        advance
        capture = -1
        it = @pos
        if @bytes.size - it < 2 || @bytes[it] != '?'.ord
          capture = next_capture
        elsif @bytes[it + 1] == ':'.ord
          @pos = it + 2
        elsif @bytes[it + 1] == '<'.ord
          name_start = it += 2
          while it != @bytes.size && Unicode.word?(@bytes[it].to_i8!.to_i32.unsafe_chr)
            it += 1
          end
          if it == @bytes.size || @bytes[it] != '>'.ord
            parse_error("named captures should be only ascii word characters")
          end
          capture = next_capture
          name = String.new(@bytes[name_start, it - name_start])
          @parsed.named_captures << NamedCapture.new(name, capture)
          @pos = it + 1
        end
        content = disjunction(capture)
        parse_error("unclosed parenthesis") if at_end? || next_char != ')'
        content
      end

      private def next_capture : Int32
        capture = @parsed.capture_count
        @parsed.capture_count += 1
        capture
      end

      private def atom_escape : Int32
        cp = next_char
        return add_node(NodeOp::AnyCharExceptNewLine) if cp == 'N'
        return quoted_sequence if cp == 'Q'
        if type = CLASS_ESCAPES[cp]?
          return add_node(NodeOp::CharType, type.value.to_i32)
        end
        if control = CONTROL_ESCAPES[cp]?
          return add_node(NodeOp::Literal, control.ord)
        end
        case cp
        when '0'
          add_node(NodeOp::Literal, 0)
        when 'c'
          parse_error("unterminated control escape") if at_end?
          control = next_char
          parse_error("Invalid control escape character '#{control}'") unless control.ascii_letter?
          add_node(NodeOp::Literal, control.ord % 32)
        when 'x'
          add_node(NodeOp::Literal, read_hex(2))
        when 'u'
          add_node(NodeOp::Literal, read_hex(6))
        else
          parse_error("unknown atom escape '#{cp}'") unless SYNTAX.includes?(cp)
          add_node(NodeOp::Literal, cp.ord)
        end
      end

      private def quoted_sequence : Int32
        index = add_node(NodeOp::Sequence)
        quote_end = @source.byte_index("\\E", @pos) || @bytes.size
        while @pos < quote_end
          add_node(NodeOp::Literal, next_char.ord)
        end
        close_node(index)
        @pos += 2 if quote_end != @bytes.size
        index
      end

      private def read_hex(count : Int32) : Int32
        result = 0
        count.times do
          parse_error("unterminated hex sequence") if at_end?
          cp = next_char
          digit = cp.to_i?(16)
          parse_error("invalid hex digit '#{cp}'") unless digit && cp.ascii?
          result = result * 16 + digit
        end
        result
      end

      private def read_escaped_char : Int32
        cp = next_char
        if control = CONTROL_ESCAPES[cp]?
          return control.ord
        end
        return read_hex(2) if cp == 'x'
        return read_hex(6) if cp == 'u'
        parse_error("unknown character class escape '#{cp}'") unless CLASS_SYNTAX.includes?(cp)
        cp.ord
      end

      private def character_class : Int32
        negative = !at_end? && peek == '^'
        advance if negative
        ranges = [] of CharacterRange
        ctypes = CharacterType::None
        while !at_end? && peek != ']'
          cp = next_char.ord
          if cp == '-'.ord
            ranges << CharacterRange.new(cp, cp)
            next
          end
          break if at_end?
          if cp == '\\'.ord
            if type = CLASS_ESCAPES[peek]?
              ctypes |= type
              advance
              next
            end
            cp = read_escaped_char
          end
          range = CharacterRange.new(cp, cp)
          if !at_end? && peek == '-'
            advance
            break if at_end?
            if peek != ']'
              last = next_char.ord
              last = read_escaped_char if last == '\\'.ord
              parse_error("invalid range specified") if range.min > last
              range = range.copy_with(max: last)
            else
              ranges << range
              range = CharacterRange.new('-'.ord, '-'.ord)
            end
          end
          ranges << range
        end
        parse_error("unclosed character class") if at_end?
        advance

        ignore_case = @flags.ignore_case?
        unless ignore_case
          ignore_case = ranges.all? do |range|
            lower = CharacterRange.new(RegexEngine.to_lower(range.min), RegexEngine.to_lower(range.max))
            upper = CharacterRange.new(RegexEngine.to_upper(range.min), RegexEngine.to_upper(range.max))
            ranges.includes?(lower) && ranges.includes?(upper)
          end
        end
        if ignore_case
          ranges.map! { |range| CharacterRange.new(RegexEngine.to_lower(range.min), RegexEngine.to_lower(range.max)) }
        end
        ranges = normalize(ranges)

        if ctypes.none? && !negative && ranges.size == 1 && ranges[0].min == ranges[0].max
          return add_node(NodeOp::Literal, ranges[0].min, ignore_case: ignore_case)
        end
        if !ctypes.none? && !negative && ranges.empty?
          return add_node(NodeOp::CharType, ctypes.value.to_i32)
        end
        klass = CharacterClass.new(ranges, ctypes, negative, ignore_case)
        classes = @parsed.character_classes
        index = classes.index(klass) || (classes << klass).size - 1
        add_node(NodeOp::CharClass, index)
      end

      private def normalize(ranges : Array(CharacterRange)) : Array(CharacterRange)
        return ranges if ranges.empty?
        ranges.sort_by!(&.min)
        merged = [ranges[0]]
        ranges.each(within: 1..) do |range|
          last = merged[-1]
          if last.max + 1 >= range.min
            merged[-1] = last.copy_with(max: Math.max(last.max, range.max))
          else
            merged << range
          end
        end
        merged
      end

      private def read_quantifier : Quantifier
        return Quantifier.new if at_end?
        case peek
        when '*'
          advance
          Quantifier.new(0, Quantifier::INFINITE, greedy?)
        when '+'
          advance
          Quantifier.new(1, Quantifier::INFINITE, greedy?)
        when '?'
          advance
          Quantifier.new(0, 1, greedy?)
        when '{'
          advance
          min = read_bound || 0
          max = min
          if peek == ','
            advance
            max = read_bound || Quantifier::INFINITE
          end
          parse_error("expected closing bracket") if next_char != '}'
          Quantifier.new(min, max, greedy?)
        else
          Quantifier.new
        end
      end

      private def read_bound : Int32?
        start = @pos
        result = 0
        until at_end?
          cp = peek
          return @pos == start ? nil : result unless '0' <= cp <= '9'
          result = result * 10 + (cp - '0')
          parse_error("Explicit quantifier is too big, maximum is #{MAX_REPEAT}") if result > MAX_REPEAT
          advance
        end
        result
      end

      private def greedy? : Bool
        return true if at_end? || peek != '?'
        advance
        false
      end

      private def validate_lookaround(index : Int32) : Nil
        @parsed.children(index).each do |child_index|
          child = @parsed.nodes[child_index]
          unless child.op.in?(NodeOp::Literal, NodeOp::CharClass, NodeOp::CharType, NodeOp::AnyChar,
                   NodeOp::AnyCharExceptNewLine)
            parse_error("Lookaround can only contain literals, any chars or character classes")
          end
          if child.op.literal? && Program::LOOKAROUND_OP_BEGIN <= child.value < Program::LOOKAROUND_OP_END
            parse_error("Lookaround does not support literals codepoint between 0xF0000 and 0xFFFFD")
          end
          parse_error("Quantifiers cannot be used in lookarounds") if child.quantifier != Quantifier.new
        end
      end

      private def add_node(op : NodeOp, value : Int32 = -1, quantifier : Quantifier = Quantifier.new,
                           *, ignore_case : Bool = false) : Int32
        index = @parsed.nodes.size
        parse_error("regex parsed to more than #{MAX_NODES} ast nodes") if index == MAX_NODES
        @parsed.nodes << Node.new(op, ignore_case || @flags.ignore_case?, index + 1, value, quantifier)
        index
      end

      private def close_node(index : Int32) : Nil
        @parsed.nodes[index] = @parsed.nodes[index].copy_with(children_end: @parsed.nodes.size)
      end

      private def at_end? : Bool
        @pos == @bytes.size
      end

      # Kakoune's throwing UTF-8 iterator: reading at the end or reading an
      # invalid sequence raises.
      private def peek : Char
        codepoint_at(@pos)
      end

      private def codepoint_at(index : Int32) : Char
        raise PatternError.new("Invalid utf8 in regex") if index >= @bytes.size
        cp = Utf8.codepoint(@bytes, index)
        raise PatternError.new("Invalid utf8 in regex") if cp.ord < 0
        cp
      end

      private def advance : Nil
        @pos = Math.min(@pos + Utf8.codepoint_size(@bytes[@pos]), @bytes.size) unless at_end?
      end

      private def next_char : Char
        cp = peek
        advance
        cp
      end

      private def parse_error(message : String) : NoReturn
        before = String.new(@bytes[0, @pos])
        after = String.new(@bytes[@pos..])
        raise PatternError.new("regex parse error: #{message} at '#{before}<<<HERE>>>#{after}'")
      end
    end
  end
end
