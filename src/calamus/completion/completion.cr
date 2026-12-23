module Calamus
  # The candidates an insert completer offers for the text in *range*,
  # which ends at the main cursor.
  record Completion, candidates : Array(Completion::Candidate), range : Range(Coord, Coord) do
    # A text that can replace the completed range, with *info* to show
    # beside it, such as the buffer a word comes from.
    record Candidate, text : String, info : String? = nil
  end

  # Finds the completions for the text before the main cursor of a view in
  # insert mode, as one entry of `Options::COMPLETERS`.
  #
  # Completers are values, compared by their fields. `Completers` holds
  # Kakoune's word, line and filename completers.
  #
  # ```
  # record Emoji < Calamus::Completer do
  #   def complete(view : Calamus::View) : Calamus::Completion?
  #     cursor = view.selections.main.cursor
  #     return unless cursor.column > 0 && view.buffer[cursor.line].byte_at(cursor.column.to_i - 1) == ':'.ord
  #     candidate = Calamus::Completion::Candidate.new("🙂", "smile")
  #     Calamus::Completion.new([candidate], view.buffer.char_prev(cursor)...cursor)
  #   end
  # end
  # ```
  abstract struct Completer
    # Returns the completion for the main cursor of *view*, or `nil` when
    # there is nothing to complete.
    abstract def complete(view : View) : Completion?
  end

  # Fired in a view after a completer found completions.
  record InsertCompletionShow, view : View

  # Fired in a view after its completions were dropped, with the text a
  # selected candidate replaced in each selection, or no *ranges* when no
  # candidate was selected.
  record InsertCompletionHide, view : View, ranges : Array(Selection)

  # Kakoune's insert completers.
  module Completers
    # The most candidates `Words` and `Lines` offer.
    MAX_CANDIDATES = 100

    # Words longer than this many characters are not completed.
    private MAX_WORD_CHARS = 100

    # Completes the word before the main cursor with the words of the
    # buffer, of every buffer when *all_buffers* is set, and of
    # `Options::STATIC_WORDS`, best matches first. Kakoune `word=buffer`
    # and `word=all`.
    #
    # Each candidate from another buffer, or from any buffer when
    # *all_buffers* is set, has that buffer's name as its info. Words
    # being edited at a cursor are left out.
    record Words < Completer, all_buffers : Bool = false do
      def complete(view : View) : Completion?
        buffer = view.buffer
        extra = buffer[Options::EXTRA_WORD_CHARS]
        list = view.selections
        cursor = list.main.cursor
        line = buffer[cursor.line]
        column = cursor.column.to_i
        return if column.zero? || !Unicode.word?(Completers.char_before(line, column), extra)

        prefix_begin = column
        edited = Hash(String, Int32).new(0)
        list.each_with_index do |sel, index|
          text = buffer[sel.cursor.line]
          stop = sel.cursor.column.to_i
          start, length = Completers.word_start(text, stop, extra)
          prefix_begin = start if index == list.main_index
          finish = stop
          reader = Char::Reader.new(text, stop)
          while length < MAX_WORD_CHARS && reader.has_next? && Unicode.word?(reader.current_char, extra)
            length += 1
            finish += reader.current_char_width
            reader.next_char
          end
          edited[text.byte_slice(start, finish - start)] += 1 if length < MAX_WORD_CHARS
        end

        prefix = line.byte_slice(prefix_begin, column - prefix_begin)
        editor = view.editor
        db = editor.word_db(buffer)
        matches = db.find_matching(prefix).map { |match| {match, @all_buffers ? buffer.name : nil} }
        edited.each do |word, count|
          matches.reject! { |match| match[0].candidate == word } if db.occurrences(word) <= count
        end
        if @all_buffers
          editor.buffers.each do |other|
            next if other.same?(buffer)
            editor.word_db(other).find_matching(prefix).each do |match|
              matches << {match, other.name} if match.candidate.each_char.all? { |char| Unicode.word?(char, extra) }
            end
          end
        end
        view[Options::STATIC_WORDS].each do |word|
          if match = RankedMatch.match(word, prefix)
            matches << {match, nil}
          end
        end
        matches.reject! { |match| match[0].candidate == prefix }
        matches.sort! { |a, b| a[0] <=> b[0] }

        seen = Set(String).new
        candidates = [] of Completion::Candidate
        matches.each do |match, info|
          break if candidates.size == MAX_CANDIDATES
          candidates << Completion::Candidate.new(match.candidate, info) if seen.add?(match.candidate)
        end
        Completion.new(candidates, Coord.new(cursor.line, prefix_begin)...cursor)
      end
    end

    # Returns where the word ending at byte *stop* of *text* starts, and its
    # length in characters, at most `MAX_WORD_CHARS`.
    protected def self.word_start(text : String, stop : Int32, extra : Indexable(Char)) : {Int32, Int32}
      start = stop
      length = 0
      while start > 0 && length < MAX_WORD_CHARS
        char = char_before(text, start)
        break unless Unicode.word?(char, extra)
        start -= char.bytesize
        length += 1
      end
      {start, length}
    end

    protected def self.char_before(text : String, byte : Int32) : Char
      Char::Reader.new(text, byte).previous_char
    end

    # Completes the text of the cursor line before the main cursor, leading
    # blanks aside, with the other lines of the buffer, or of every buffer
    # when *all_buffers* is set, that start the same. Kakoune `line=buffer`
    # and `line=all`.
    record Lines < Completer, all_buffers : Bool = false do
      def complete(view : View) : Completion?
        buffer = view.buffer
        cursor = view.selections.main.cursor
        prefix = trim_blanks(buffer[cursor.line].byte_slice(0, cursor.column.to_i))
        candidates = [] of Completion::Candidate
        add_candidates(candidates, buffer, prefix, cursor.line.to_i)
        if @all_buffers
          view.editor.buffers.each do |other|
            add_candidates(candidates, other, prefix, nil) unless other.same?(buffer)
          end
        end
        return if candidates.empty?
        candidates.sort_by!(&.text).uniq!(&.text)
        Completion.new(candidates, buffer.advance(cursor, -prefix.bytesize)...cursor)
      end

      private def add_candidates(candidates : Array(Completion::Candidate), buffer : Buffer, prefix : String, skipped : Int32?) : Nil
        buffer.line_count.to_i.times do |line|
          next if line == skipped
          text = buffer[line]
          text = trim_blanks(text.byte_slice(0, text.bytesize - 1))
          next if text.empty? || !text.starts_with?(prefix)
          candidates << Completion::Candidate.new(text)
          return if candidates.size == MAX_CANDIDATES
        end
      end

      private def trim_blanks(text : String) : String
        text.lstrip { |char| Unicode.horizontal_blank?(char) }
      end
    end

    # Completes the file name before the main cursor, made of letters,
    # digits and `/._-`, from the directories of `Options::PATH`, or as an
    # absolute path when it starts with `/` or `~`. Kakoune `filename`, and
    # without *require_slash* the explicit file completion.
    #
    # Names matching `Options::IGNORED_FILES` are left out unless the
    # typed name matches it too. Directories end with `/`.
    record Filenames < Completer, require_slash : Bool = true do
      def complete(view : View) : Completion?
        buffer = view.buffer
        cursor = view.selections.main.cursor
        line = buffer[cursor.line]
        column = cursor.column.to_i
        start = column
        while start > 0 && filename_byte?(line.byte_at(start - 1))
          start -= 1
        end
        start -= 1 if 0 < start < column && line.byte_at(start) == '/'.ord && line.byte_at(start - 1) == '~'.ord

        prefix = line.byte_slice(start, column - start)
        return if @require_slash && !prefix.includes?('/')
        return if prefix.starts_with?("//")

        ignored = view[Options::IGNORED_FILES]
        candidates = [] of Completion::Candidate
        if prefix.starts_with?('/') || prefix.starts_with?('~')
          Filenames.matching(prefix, ignored).each { |name| candidates << Completion::Candidate.new(name) }
        else
          buffer_dir = buffer.path.try { |path| File.dirname(path) + "/" } || ""
          visited = [] of String
          view[Options::PATH].each do |entry|
            dir = Filenames.expand(entry, buffer_dir)
            dir = Buffer.real_path(dir) unless dir.empty?
            dir += "/" unless dir.empty? || dir.ends_with?('/')
            next if visited.includes?(dir)
            Filenames.matching(dir + prefix, ignored).each do |name|
              candidates << Completion::Candidate.new(name.byte_slice(dir.bytesize))
            end
            visited << dir
          end
        end
        return if candidates.empty?
        Completion.new(candidates, Coord.new(cursor.line, start)...cursor)
      end

      private def filename_byte?(byte : UInt8) : Bool
        char = byte.unsafe_chr
        char.ascii_alphanumeric? || char.in?('/', '.', '_', '-')
      end

      protected def self.expand(path : String, buffer_dir : String) : String
        # Returns *path* with a leading `~` expanded to the home directory and
        # a leading `%` to *buffer_dir* when it is not empty.
        head = path[0, 2]? || path
        if head == "~" || head == "~/"
          Path.home.to_s + path[1..]
        elsif (head == "%" || head == "%/") && !buffer_dir.empty?
          buffer_dir + path[1..]
        else
          path
        end
      end

      protected def self.matching(prefix : String, ignored : Pattern?) : Array(String)
        # Returns the names in the directory of *prefix* that match the rest
        # of it, best first, each after that directory as *prefix* spells it.
        slash = prefix.rindex('/')
        dirname = slash ? prefix[..slash] : ""
        name_prefix = slash ? prefix[slash + 1..] : prefix
        ignored = nil if ignored.try &.matches?(name_prefix)
        directory = expand(dirname, "")
        matches = [] of RankedMatch
        entries(directory.empty? ? "./" : directory).each do |name|
          next if ignored.try &.matches?(name)
          if match = RankedMatch.match(name, name_prefix)
            matches << match
          end
        end
        matches.sort!.map { |match| dirname + match.candidate }
      end

      private def self.entries(directory : String) : Array(String)
        # Returns the entries of *directory*, directories ending with `/`,
        # or none when it cannot be read.
        Dir.entries(directory).compact_map do |name|
          next if name.empty?
          path = File.join(directory, name)
          info = File.info?(path)
          next unless info
          info.directory? ? name + "/" : name
        end
      rescue File::Error
        [] of String
      end
    end
  end
end
