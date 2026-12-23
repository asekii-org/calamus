module Calamus
  # The words of a buffer and how often each occurs, as Kakoune keeps them
  # for insert completion.
  #
  # The database follows the buffer's edits, rescanning only changed lines
  # when queried. Words are runs of letters, digits and the extra word
  # characters; runs longer than 100 bytes are skipped.
  #
  # ```
  # db = WordDB.new(Buffer.new("tchou mutch\ntchou\n"))
  # db.occurrences("tchou")                 # => 2
  # db.find_matching("tc").map(&.candidate) # => ["tchou", "mutch"] in any order
  # ```
  class WordDB
    private class Entry
      getter letters : UInt64
      property refcount : Int32 = 1

      def initialize(@letters : UInt64)
      end
    end

    # Returns the buffer whose words this database keeps.
    getter buffer : Buffer

    # Returns the characters that count as word characters besides letters
    # and digits.
    getter extra_word_chars : Array(Char)

    @words = {} of String => Entry
    @lines = [] of String
    @timestamp : Int32 = 0

    # Creates the database of the words in *buffer*.
    def initialize(@buffer : Buffer, extra_word_chars : Indexable(Char) = DEFAULT_EXTRA_WORD_CHARS)
      @extra_word_chars = extra_word_chars.to_a
      rebuild
    end

    # Sets the extra word characters and rescans the buffer.
    def extra_word_chars=(chars : Indexable(Char)) : Indexable(Char)
      @extra_word_chars = chars.to_a
      rebuild
      chars
    end

    # Returns the words matching *query*, unsorted; sort them to rank them.
    def find_matching(query : String) : Array(RankedMatch)
      update
      query_letters = RankedMatch.used_letters(query)
      result = [] of RankedMatch
      @words.each do |word, entry|
        if match = RankedMatch.match(word, entry.letters, query, query_letters)
          result << match
        end
      end
      result
    end

    # Returns how many times *word* occurs in the buffer.
    def occurrences(word : String) : Int32
      update
      @words[word]?.try(&.refcount) || 0
    end

    private def rebuild : Nil
      @words.clear
      @lines = Array(String).new(@buffer.line_count.to_i) do |line|
        @buffer[line].tap { |text| add_words(text) }
      end
      @timestamp = @buffer.timestamp
    end

    private def update : Nil
      modifications = @buffer.line_modifications(@timestamp)
      @timestamp = @buffer.timestamp
      return if modifications.empty?

      new_lines = Array(String).new(@buffer.line_count.to_i)
      old_line = 0
      modifications.each do |modification|
        while old_line < modification.old_line.to_i
          new_lines << @lines[old_line]
          old_line += 1
        end
        removed_end = (modification.old_line + modification.num_removed).to_i
        while old_line < removed_end
          remove_words(@lines[old_line])
          old_line += 1
        end
        modification.num_added.to_i.times do |offset|
          text = @buffer[modification.new_line + offset]
          new_lines << text
          add_words(text)
        end
      end
      while old_line < @lines.size
        new_lines << @lines[old_line]
        old_line += 1
      end
      @lines = new_lines
    end

    private def add_words(line : String) : Nil
      Unicode.each_word(line, @extra_word_chars) do |word|
        if entry = @words[word]?
          entry.refcount += 1
        else
          @words[word] = Entry.new(RankedMatch.used_letters(word))
        end
      end
    end

    private def remove_words(line : String) : Nil
      Unicode.each_word(line, @extra_word_chars) do |word|
        entry = @words[word]
        entry.refcount -= 1
        @words.delete(word) if entry.refcount == 0
      end
    end
  end
end
