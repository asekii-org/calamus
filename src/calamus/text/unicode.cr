require "unicodeutil"

module Calamus
  # Selects what counts as a word for word motions.
  enum WordType
    # Letters, digits and the extra word characters.
    Word
    # Any run of non-blank characters.
    BigWord
  end

  # The category of a character for word motions.
  enum CharCategory
    Blank
    EndOfLine
    Word
    Punctuation
  end

  # Characters that count as word characters besides letters and digits,
  # unless a caller passes its own.
  DEFAULT_EXTRA_WORD_CHARS = Slice.new(1, '_', read_only: true)

  # :nodoc:
  # Character classification shared by selectors, motions and regex.
  # Negative codepoints are stray bytes from invalid UTF-8 and classify as
  # punctuation of width 1.
  module Unicode
    extend self

    @[AlwaysInline]
    def eol?(c : Char) : Bool
      c == '\n'
    end

    # Whitespace per the ECMAScript regex spec, minus vertical tab.
    def horizontal_blank?(c : Char) : Bool
      case c.ord
      when 0x09, 0x0C, 0x20, 0xA0, 0xFEFF, 0x1680, 0x2000..0x200A,
           0x2028, 0x2029, 0x202F, 0x205F, 0x3000
        true
      else
        false
      end
    end

    # Line terminators per the ECMAScript regex spec, plus vertical tab, or
    # horizontal blanks.
    def blank?(c : Char) : Bool
      case c.ord
      when 0x0A, 0x0D, 0x0B, 0x2028, 0x2029
        true
      else
        horizontal_blank?(c)
      end
    end

    @[AlwaysInline]
    def valid?(c : Char) : Bool
      0 <= c.ord <= 0x10FFFF
    end

    def word?(c : Char, extra : Indexable(Char) = DEFAULT_EXTRA_WORD_CHARS) : Bool
      ord = c.ord
      alnum = if ord < 128
                c.ascii_alphanumeric?
              else
                valid?(c) && c.alphanumeric?
              end
      alnum || extra.includes?(c)
    end

    def word?(c : Char, type : WordType, extra : Indexable(Char) = DEFAULT_EXTRA_WORD_CHARS) : Bool
      type.big_word? ? !blank?(c) : word?(c, extra)
    end

    def punctuation?(c : Char, extra : Indexable(Char) = DEFAULT_EXTRA_WORD_CHARS) : Bool
      !(word?(c, extra) || blank?(c))
    end

    def identifier?(c : Char) : Bool
      c.ascii_alphanumeric? || c == '_' || c == '-'
    end

    # Yields the start, byte size and display width of each grapheme
    # cluster of *bytes*, segmenting from byte *from*, which must start a
    # cluster.
    #
    # Clusters follow kitty's rules (unicodeutil), so they match the cells
    # a terminal draws. C0 and C1 controls, DEL, stray bytes and other
    # invalid codepoints are clusters of their own, one column wide.
    def each_cluster(bytes : Bytes, from : Int32 = 0, & : Int32, Int32, Int32 ->) : Nil
      placer = UnicodeUtil::Cells::Placer.new
      it = Utf8::SliceIterator.new(bytes, from)
      end_it = Utf8::SliceIterator.new(bytes, bytes.size)
      start = -1
      width = 0
      while it != end_it
        index = it.index
        byte = it.value
        if 0x20 <= byte < 0x7F && placer.plain?
          yield start, index - start, width if start >= 0
          placer.plain!(byte.to_i32, 1)
          start, width = index, 1
          it = it.succ
          next
        end
        cp, after = Utf8.read(it, end_it)
        ord = cp.ord
        if lone?(ord)
          yield start, index - start, width if start >= 0
          yield index, after.index - index, 1
          placer.reset
          start = -1
        else
          if placer.put(ord).start? || start < 0
            yield start, index - start, width if start >= 0
            start = index
          end
          width = placer.width
        end
        it = after
      end
      yield start, bytes.size - start, width if start >= 0
    end

    # Returns the start and the end of the grapheme cluster holding byte
    # *index* of *bytes*, which must be inside *bytes*.
    def cluster_at(bytes : Bytes, index : Int32) : {Int32, Int32}
      each_cluster(bytes, cluster_boundary(bytes, index)) do |start, size|
        return {start, start + size} if index < start + size
      end
      {index, index + 1}
    end

    private POLICY = UnicodeUtil::Cells::Policy.new

    # Returns the nearest offset at or before *index* where segmenting can
    # start: the text start, a control or invalid codepoint, a codepoint
    # that always opens a cell after one that never joins the next, or a
    # pictograph after a pictograph, VS16 or skin tone.
    private def cluster_boundary(bytes : Bytes, index : Int32) : Int32
      begin_it = Utf8::SliceIterator.new(bytes, 0)
      i = Utf8.character_start(Utf8::SliceIterator.new(bytes, index), begin_it).index
      while i > 0
        ord = Utf8.codepoint(bytes, i).ord
        return i if lone?(ord)
        props = UnicodeUtil.properties(ord)
        if props.plain? && 1 <= POLICY.cells(props) <= 2
          before = Utf8.prev_codepoint(bytes, i).not_nil!.ord
          return i if lone?(before) || UnicodeUtil.properties(before).plain?
        elsif props.extended_pictographic?
          # Only a ZWJ or a Prepend joins a pictograph to what precedes it.
          before = Utf8.prev_codepoint(bytes, i).not_nil!.ord
          return i if UnicodeUtil.properties(before).extended_pictographic? || before == 0xFE0F || 0x1F3FB <= before <= 0x1F3FF
        end
        i = Utf8.character_start(Utf8::SliceIterator.new(bytes, i - 1), begin_it).index
      end
      0
    end

    # Returns `true` for codepoints that are clusters of their own.
    @[AlwaysInline]
    private def lone?(ord : Int32) : Bool
      ord < 0x20 || UnicodeUtil.properties(ord).invalid?
    end

    def categorize(c : Char, extra : Indexable(Char) = DEFAULT_EXTRA_WORD_CHARS, type : WordType = WordType::Word) : CharCategory
      return CharCategory::EndOfLine if eol?(c)
      return CharCategory::Blank if horizontal_blank?(c)
      return CharCategory::Word if type.big_word? || word?(c, extra)
      CharCategory::Punctuation
    end

    def to_lower(c : Char) : Char
      valid?(c) ? c.downcase : c
    end

    def to_upper(c : Char) : Char
      valid?(c) ? c.upcase : c
    end

    def lower?(c : Char) : Bool
      valid?(c) && c.lowercase?
    end

    def upper?(c : Char) : Bool
      valid?(c) && c.uppercase?
    end

    # Words longer than this many bytes are skipped by `#each_word`.
    WORD_LENGTH_LIMIT = 100

    # Yields each run of word characters in *text*, skipping runs longer
    # than `WORD_LENGTH_LIMIT` bytes.
    def each_word(text : String, extra : Indexable(Char) = DEFAULT_EXTRA_WORD_CHARS, & : String ->) : Nil
      bytes = text.to_slice
      begin_it, end_it = Utf8.iterators(bytes)
      word_end = begin_it
      loop do
        it = word_begin = word_end
        while it != end_it
          c, it = Utf8.read(it, end_it)
          break if word?(c, extra)
          word_begin = it
        end
        word_end = it
        while it != end_it
          c, it = Utf8.read(it, end_it)
          break unless word?(c, extra)
          word_end = it
        end
        break if word_begin == end_it
        length = word_end - word_begin
        yield text.byte_slice(word_begin - begin_it, length) if length <= WORD_LENGTH_LIMIT
      end
    end
  end
end
