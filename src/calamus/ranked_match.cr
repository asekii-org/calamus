module Calamus
  # A completion candidate that matches a query, ranked as Kakoune ranks
  # completions.
  #
  # A candidate matches when the query's characters appear in it in order,
  # with smart case: a lowercase query character matches either case.
  # Sorting puts the best match first: full matches, then prefixes, base
  # names after the last `/`, word-boundary matches, contiguous matches,
  # and single words, then more whole words, earlier last matched
  # characters, `#input_sequence_number`, and finally the candidates
  # themselves.
  #
  # ```
  # matches = ["source_data", "source", "resource"].compact_map { |word| RankedMatch.match(word, "so") }
  # matches.sort.map(&.candidate) # => ["source", "source_data", "resource"]
  # ```
  struct RankedMatch
    include Comparable(RankedMatch)

    # Order matters: a higher bit takes precedence when comparing.
    @[Flags]
    private enum Flags
      SingleWord       = 1 << 0
      Contiguous       = 1 << 1
      OnlyWordBoundary = 1 << 2
      Prefix           = 1 << 3
      BaseName         = 1 << 4
      SmartFullMatch   = 1 << 5
      FullMatch        = 1 << 6
    end

    private NO_EXTRA = [] of Char

    private UPPER_MASK = 0xFFFFFFC000000_u64

    # Returns the matched candidate.
    getter candidate : String

    # Returns the position of the candidate in its source list, which
    # breaks ties between otherwise equal matches.
    property input_sequence_number : Int32 = 0

    @flags : Flags
    @full_word_match_count : Int32
    @word_boundary_match_count : Int32
    @max_index : Int32

    private def initialize(@candidate : String, @flags : Flags = Flags::None, @full_word_match_count : Int32 = 0,
                           @word_boundary_match_count : Int32 = 0, @max_index : Int32 = 0)
    end

    # Returns the match of *candidate* for *query*, or `nil` when it does
    # not match. Every candidate matches an empty query.
    def self.match(candidate : String, query : String) : RankedMatch?
      build(candidate, query) { true }
    end

    # Matches like `.match`, first rejecting candidates that lack a letter
    # of the query, from letter sets made by `.used_letters`.
    protected def self.match(candidate : String, candidate_letters : UInt64, query : String, query_letters : UInt64) : RankedMatch?
      build(candidate, query) do
        letters_match?(lower_letters(query_letters), lower_letters(candidate_letters)) &&
          letters_match?(query_letters & UPPER_MASK, candidate_letters & UPPER_MASK)
      end
    end

    # Returns the set of ASCII letters, `_`, `-` and other bytes in *text*,
    # one bit each.
    protected def self.used_letters(text : String) : UInt64
      letters = 0_u64
      text.each_byte do |byte|
        bit = case byte
              when 'a'.ord..'z'.ord then byte - 'a'.ord
              when 'A'.ord..'Z'.ord then byte - 'A'.ord + 26
              when '_'.ord          then 53
              when '-'.ord          then 54
              else                       63
              end
        letters |= 1_u64 << bit
      end
      letters
    end

    # Returns `-1` when this match ranks before *other*, `1` when after,
    # and `0` when they rank the same.
    def <=>(other : RankedMatch) : Int32
      return -1 if better?(other)
      return 1 if other.better?(self)
      0
    end

    # Returns `true` when both matches are for the same candidate.
    def ==(other : RankedMatch) : Bool
      @candidate == other.candidate
    end

    def hash(hasher)
      @candidate.hash(hasher)
    end

    protected def better?(other : RankedMatch) : Bool
      diff = @flags ^ other.@flags
      return (@flags & diff).value > (other.@flags & diff).value unless diff.none?

      # A single word should not count boundaries from other words.
      if (@flags & (Flags::Prefix | Flags::SingleWord)).none? &&
         @word_boundary_match_count != other.@word_boundary_match_count
        return @word_boundary_match_count > other.@word_boundary_match_count
      end
      return @full_word_match_count > other.@full_word_match_count if @full_word_match_count != other.@full_word_match_count
      return @max_index < other.@max_index if @max_index != other.@max_index
      return @input_sequence_number < other.input_sequence_number if @input_sequence_number != other.input_sequence_number
      candidate_before?(other.candidate)
    end

    # Compares the candidates at their first different character: a word
    # boundary first, then lowercase, then by codepoint with `/` lowest.
    private def candidate_before?(other : String) : Bool
      begin1, end1 = Utf8.iterators(@candidate.to_slice)
      begin2, end2 = Utf8.iterators(other.to_slice)
      it1, it2 = begin1, begin2
      last1, last2 = begin1, begin2
      loop do
        while it1 != end1 && it2 != end2 && it1.value == it2.value
          it1 = it1.succ
          it2 = it2.succ
        end
        return it1 == end1 && it2 != end2 if it1 == end1 || it2 == end2

        it1 = Utf8.character_start(it1, last1)
        it2 = Utf8.character_start(it2, last2)
        start1, start2 = it1, it2
        cp1, it1 = Utf8.read(it1, end1)
        cp2, it2 = Utf8.read(it2, end2)
        if cp1 != cp2
          boundary1 = RankedMatch.word_boundary?(Utf8.prev_codepoint(start1, begin1), cp1)
          boundary2 = RankedMatch.word_boundary?(Utf8.prev_codepoint(start2, begin2), cp2)
          return boundary1 if boundary1 != boundary2

          lower1 = Unicode.lower?(cp1)
          lower2 = Unicode.lower?(cp2)
          return lower1 if lower1 != lower2

          return RankedMatch.order(cp1) < RankedMatch.order(cp2)
        end
        last1, last2 = it1, it2
      end
    end

    protected def self.word_boundary?(prev : Char?, c : Char) : Bool
      prev_word = prev ? Unicode.word?(prev, NO_EXTRA) : false
      prev_lower = prev ? Unicode.lower?(prev) : false
      prev_word != Unicode.word?(c, NO_EXTRA) || prev_lower != Unicode.lower?(c)
    end

    protected def self.order(c : Char) : Int32
      c == '/' ? 0 : c.ord
    end

    private def self.build(candidate : String, query : String, &) : RankedMatch?
      return nil if query.bytesize > candidate.bytesize
      return new(candidate) if query.empty?
      return nil unless yield

      bytes = candidate.to_slice
      query_bytes = query.to_slice
      subsequence = subsequence_match(bytes, query_bytes)
      return nil unless subsequence
      max_index, single_word = subsequence

      flags = Flags::None
      flags |= Flags::SingleWord if single_word

      base = base_name_start(bytes)
      if base == 0 || subsequence_match(bytes[base..], query_bytes)
        flags |= Flags::BaseName
        flags |= Flags::Prefix if bytes.size - base >= query_bytes.size && smart_prefix?(bytes[base..], query_bytes)
      end

      if found = contiguous_index(bytes, query_bytes)
        flags |= Flags::Contiguous
        flags |= Flags::SingleWord if codepoints(query_bytes).all? { |c| Unicode.word?(c) }
        if found == 0
          flags |= Flags::Prefix
          if query_bytes.size == bytes.size
            flags |= Flags::SmartFullMatch
            flags |= Flags::FullMatch if candidate == query
          end
        end
      end

      boundary_count = word_boundary_match_count(bytes, query_bytes)
      flags |= Flags::OnlyWordBoundary if boundary_count == query_bytes.size
      new(candidate, flags, full_word_match_count(candidate, query), boundary_count, max_index)
    end

    private def self.lower_letters(letters : UInt64) : UInt64
      ((letters & UPPER_MASK) >> 26) | (letters & ~UPPER_MASK)
    end

    private def self.letters_match?(query : UInt64, letters : UInt64) : Bool
      query & letters == query
    end

    private def self.smartcase_eq?(candidate : Char, query : Char) : Bool
      query == (Unicode.lower?(query) ? Unicode.to_lower(candidate) : candidate)
    end

    # Kakoune compares bytes here: bytes past ASCII only match themselves.
    private def self.byte_smartcase_eq?(candidate : UInt8, query : UInt8) : Bool
      return candidate == query if query >= 0x80 || !query.unsafe_chr.ascii_lowercase?
      candidate < 0x80 && candidate.unsafe_chr.downcase.ord == query
    end

    private def self.codepoints(bytes : Bytes) : Array(Char)
      it, end_it = Utf8.iterators(bytes)
      result = [] of Char
      while it != end_it
        c, it = Utf8.read(it, end_it)
        result << c
      end
      result
    end

    # Returns the index of the last character of *bytes* matched by the
    # last character of *query*, and whether the match stays in one word.
    private def self.subsequence_match(bytes : Bytes, query : Bytes) : {Int32, Bool}?
      single_word = true
      max_index = -1
      index = 0
      it, end_it = Utf8.iterators(bytes)
      query_it, query_end = Utf8.iterators(query)
      while query_it != query_end
        return nil if it == end_it
        c, query_it = Utf8.read(query_it, query_end)
        single_word = false if single_word && !Unicode.word?(c)
        loop do
          str_c, it = Utf8.read(it, end_it)
          break if smartcase_eq?(str_c, c)
          single_word = false if max_index != -1 && single_word && !Unicode.word?(str_c)
          index += 1
          return nil if it == end_it
        end
        max_index = index
        index += 1
      end
      {max_index, single_word}
    end

    # Returns the index after the last `/` before the final byte, or 0.
    private def self.base_name_start(bytes : Bytes) : Int32
      index = bytes.size - 2
      while index >= 0
        return index + 1 if bytes[index] == '/'.ord
        index -= 1
      end
      0
    end

    private def self.smart_prefix?(bytes : Bytes, query : Bytes) : Bool
      it, end_it = Utf8.iterators(bytes)
      query_it, query_end = Utf8.iterators(query)
      while query_it != query_end
        return false if it == end_it
        q, query_it = Utf8.read(query_it, query_end)
        c, it = Utf8.read(it, end_it)
        return false unless smartcase_eq?(c, q)
      end
      true
    end

    private def self.contiguous_index(bytes : Bytes, query : Bytes) : Int32?
      (0..bytes.size - query.size).each do |start|
        return start if query.each_with_index.all? { |byte, offset| byte_smartcase_eq?(bytes[start + offset], byte) }
      end
      nil
    end

    private def self.full_word_match_count(candidate : String, query : String) : Int32
      words = [] of String
      Unicode.each_word(candidate, NO_EXTRA) { |word| words << word }
      count = 0
      Unicode.each_word(query, NO_EXTRA) { |word| count += 1 if words.includes?(word) }
      count
    end

    # Counts query characters matched, in order, by characters of *bytes*
    # that start a word or a camel-case hump.
    private def self.word_boundary_match_count(bytes : Bytes, query : Bytes) : Int32
      query_chars = codepoints(query)
      query_index = 0
      count = 0
      prev = nil.as(Char?)
      it, end_it = Utf8.iterators(bytes)
      while it != end_it
        c, it = Utf8.read(it, end_it)
        boundary = prev.nil? ||
                   (!Unicode.word?(prev, NO_EXTRA) && Unicode.word?(c, NO_EXTRA)) ||
                   (Unicode.lower?(prev) && Unicode.upper?(c))
        prev = c
        next unless boundary

        lower = Unicode.to_lower(c)
        (query_index...query_chars.size).each do |index|
          q = query_chars[index]
          if q == (Unicode.lower?(q) ? lower : c)
            count += 1
            query_index = index + 1
            break
          end
        end
        break if query_index == query_chars.size
      end
      count
    end
  end
end
