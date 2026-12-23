module Calamus
  # Raised when the source of a `Pattern` is not a valid regex.
  class PatternError < ArgumentError
  end

  # A compiled regex for searching buffers and strings.
  #
  # The syntax is Kakoune's, described in the README. Matching takes time
  # linear in the length of the text.
  #
  # ```
  # pattern = Pattern.new(%q((?<key>\w+)=(\d+)))
  # match = pattern.match("width=80").not_nil!
  # match["key"] # => "width"
  # match[2]     # => "80"
  # ```
  class Pattern
    getter source : String
    @flags : RegexEngine::CompileFlags
    @forward_program : RegexEngine::Program
    @backward_program : RegexEngine::Program?

    # Compiles *source*.
    #
    # Without *groups* only the whole match is recorded: the groups still
    # count, but never take part in a match. *optimize* spends more time
    # compiling to match faster.
    #
    # Raises `PatternError` when *source* is invalid.
    def initialize(@source : String, *, groups : Bool = true, optimize : Bool = false)
      flags = RegexEngine::CompileFlags::None
      flags |= RegexEngine::CompileFlags::NoSubs unless groups
      flags |= RegexEngine::CompileFlags::Optimize if optimize
      @flags = flags
      @forward_program = RegexEngine.compile(source, flags)
    end

    # :nodoc:
    # The backward program is compiled on first use, as most patterns only
    # ever search forward.
    protected def program(backward : Bool = false) : RegexEngine::Program
      return @forward_program unless backward
      @backward_program ||= RegexEngine.compile(@source, @flags | RegexEngine::CompileFlags[Backward, NoForward])
    end

    # Returns the number of groups, not counting the whole match.
    def group_count : Int32
      @forward_program.save_count // 2 - 1
    end

    # Returns the index of the group named *name*, or `nil`.
    def group_index(name : String) : Int32?
      @forward_program.named_captures.find { |capture| capture.name == name }.try &.index
    end

    # Returns whether all of *string* matches.
    def full_match?(string : String) : Bool
      first, last = Utf8.iterators(string.to_slice)
      vm(RegexEngine::Mode[AnyMatch, NoSaves]).exec(first, last, first, last)
    end

    # Returns the match of all of *string*, or `nil`.
    def full_match(string : String) : PatternMatch?
      first, last = Utf8.iterators(string.to_slice)
      vm = vm(RegexEngine::Mode::None)
      vm.exec(first, last, first, last) ? PatternMatch.new(self, string, vm.captures) : nil
    end

    # Returns whether *string* holds a match after *byte_offset*, or before
    # it when *backward*.
    #
    # *byte_offset* defaults to the start, or the end when *backward*, and
    # must be the start of a character. Anchors and lookarounds see all of
    # *string*. Raises `IndexError` when *byte_offset* is outside *string*
    # or inside a character.
    def matches?(string : String, byte_offset : Int? = nil, *, backward : Bool = false) : Bool
      !search(string, byte_offset, backward, RegexEngine::Mode[AnyMatch, NoSaves]).nil?
    end

    # Returns the first match in *string* after *byte_offset*, or the last
    # one before it when *backward*, or `nil`.
    #
    # The offset and errors are the same as for `#matches?`.
    def match(string : String, byte_offset : Int? = nil, *, backward : Bool = false) : PatternMatch?
      vm = search(string, byte_offset, backward, RegexEngine::Mode::None)
      vm ? PatternMatch.new(self, string, vm.captures) : nil
    end

    # Yields each match in *string* from the start, or from the end when
    # *backward*.
    def each_match(string : String, *, backward : Bool = false, & : PatternMatch ->) : Nil
      first, last = Utf8.iterators(string.to_slice)
      mode = backward ? RegexEngine::Mode[Search, Backward] : RegexEngine::Mode::Search
      matches = RegexEngine::MatchIterator.new(vm(mode, backward), first, last, first, last)
      while match = matches.next_match
        yield PatternMatch.new(self, string, match.saves)
      end
    end

    def_equals_and_hash @source, @flags

    def to_s(io : IO) : Nil
      io << @source
    end

    def inspect(io : IO) : Nil
      io << "Pattern("
      @source.inspect(io)
      io << ')'
    end

    private def search(string : String, byte_offset : Int?, backward : Bool,
                       mode : RegexEngine::Mode) : RegexEngine::VM(Utf8::SliceIterator)?
      bytes = string.to_slice
      offset = byte_offset || (backward ? bytes.size : 0)
      raise IndexError.new("byte offset #{offset} is outside the string") unless 0 <= offset <= bytes.size
      if offset < bytes.size && bytes[offset] & 0xC0 == 0x80
        raise IndexError.new("byte offset #{offset} is inside a character")
      end
      first, last = Utf8.iterators(bytes)
      pos = Utf8::SliceIterator.new(bytes, offset.to_i32)
      vm = vm(mode | RegexEngine::Mode::Search | (backward ? RegexEngine::Mode::Backward : RegexEngine::Mode::None), backward)
      found = backward ? vm.exec(first, pos, first, last) : vm.exec(pos, last, first, last)
      found ? vm : nil
    end

    private def vm(mode : RegexEngine::Mode, backward : Bool = false) : RegexEngine::VM(Utf8::SliceIterator)
      RegexEngine::VM(Utf8::SliceIterator).new(program(backward), mode)
    end
  end

  # The text a `Pattern` matched in a string, with the text of each group.
  #
  # Group 0 is the whole match.
  struct PatternMatch
    getter pattern : Pattern
    getter string : String

    # Byte offsets in `#string`, two per group, -1 for the groups that did
    # not take part.
    @offsets : Array(Int32)

    protected def initialize(@pattern : Pattern, @string : String, saves : Array(Utf8::SliceIterator?))
      @offsets = saves.map { |save| save.try(&.index) || -1 }
    end

    # Returns the number of groups, the whole match included.
    def size : Int32
      @offsets.size // 2
    end

    # Returns the byte offset in `#string` where group *index* starts.
    #
    # Raises `IndexError` when the group does not exist or did not take part.
    def byte_begin(index : Int = 0) : Int32
      @offsets[matched_group(index) * 2]
    end

    # Returns the byte offset in `#string` after the end of group *index*.
    #
    # Raises `IndexError` when the group does not exist or did not take part.
    def byte_end(index : Int = 0) : Int32
      @offsets[matched_group(index) * 2 + 1]
    end

    # Returns the text of group *index*.
    #
    # Raises `IndexError` when the group does not exist or did not take part.
    def [](index : Int) : String
      text(matched_group(index))
    end

    # Returns the text of group *index*, or `nil` when the group does not
    # exist or did not take part.
    def []?(index : Int) : String?
      return unless 0 <= index < size && @offsets[index * 2] >= 0
      text(index.to_i32)
    end

    # Returns the text of the group named *name*.
    #
    # Raises `KeyError` when the pattern has no such group, and `IndexError`
    # when the group did not take part.
    def [](name : String) : String
      index = @pattern.group_index(name) || raise KeyError.new("capture group '#{name}' does not exist")
      self[index]? || raise IndexError.new("capture group '#{name}' was not matched")
    end

    # Returns the text of the group named *name*, or `nil` when the pattern
    # has no such group or the group did not take part.
    def []?(name : String) : String?
      @pattern.group_index(name).try { |index| self[index]? }
    end

    # Returns the texts of all groups, `nil` for those that did not take part.
    def to_a : Array(String?)
      Array(String?).new(size) { |index| self[index]? }
    end

    def to_s(io : IO) : Nil
      io << text(0)
    end

    def inspect(io : IO) : Nil
      io << "PatternMatch("
      to_a.each_with_index do |group, index|
        io << ' ' unless index.zero?
        group.inspect(io)
      end
      io << ')'
    end

    private def matched_group(index : Int) : Int32
      unless 0 <= index < size
        raise IndexError.new("capture group #{index} does not exist")
      end
      raise IndexError.new("capture group #{index} was not matched") if @offsets[index * 2] < 0
      index.to_i32
    end

    private def text(index : Int32) : String
      first = @offsets[index * 2]
      @string.byte_slice(first, @offsets[index * 2 + 1] - first)
    end
  end
end
