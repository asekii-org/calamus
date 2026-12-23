module Calamus
  # An option of any value type, as `OptionChanged` reports it.
  #
  # Declare options as `Option(T)` constants.
  abstract class OptionKey
    @@next_id = Atomic(Int32).new(0)

    # Returns the name the option is shown under.
    getter name : String

    # Indexes the option's slot in each `Scope`.
    protected getter id : Int32

    def initialize(@name : String)
      @id = @@next_id.add(1)
    end

    def to_s(io : IO) : Nil
      io << @name
    end

    def inspect(io : IO) : Nil
      io << "Option(" << @name << ')'
    end
  end

  # An option holding a `T`, read and set in any `Scope`, that has the value
  # *default* where no scope sets it.
  #
  # Declare options once, as constants:
  #
  # ```
  # WRAP_WIDTH = Calamus::Option(Int32).new("wrap_width", 80)
  #
  # editor[WRAP_WIDTH] = 72
  # view[WRAP_WIDTH] # => 72
  # ```
  #
  # Scopes store values as given, so values must not be mutated once set.
  class Option(T) < OptionKey
    getter default : T

    def initialize(name : String, @default : T)
      super(name)
    end
  end

  # The options the editor itself reads.
  module Options
    # The width of a tab character, in columns.
    TABSTOP = Option(Int32).new("tabstop", 8)

    # The width of one indentation level, in columns; `0` indents with tabs.
    INDENTWIDTH = Option(Int32).new("indentwidth", 4)

    # The characters besides letters and digits that make up words.
    EXTRA_WORD_CHARS = Option(Indexable(Char)).new("extra_word_chars", DEFAULT_EXTRA_WORD_CHARS)

    # The bracket pairs matching moves between, each opening character
    # followed by its closing one.
    MATCHING_PAIRS = Option(Indexable(Char)).new("matching_pairs", Selectors::DEFAULT_MATCHING_PAIRS)

    # Whether `Actions::Align` pads with tabs before spaces.
    ALIGNTAB = Option(Bool).new("aligntab", false)

    # The directories `Actions::GotoFile` searches for relative file names,
    # in order; `"%/"` stands for the directory of the current buffer's
    # file.
    PATH = Option(Indexable(String)).new("path", {"./", "%/", "/usr/include"}.as(Indexable(String)))

    # The file names `Completers::Filenames` leaves out, or `nil` to keep
    # all: by default hidden files and object files.
    IGNORED_FILES = Option(Pattern?).new("ignored_files", Pattern.new(%q(^(\..*|.*\.(o|so|a))$)))

    # The completers `Actions::UpdateCompletion` tries in order, the first
    # with candidates winning.
    COMPLETERS = Option(Indexable(Completer)).new("completers",
      {Completers::Filenames.new.as(Completer), Completers::Words.new(all_buffers: true).as(Completer)}.as(Indexable(Completer)))

    # Whether `Actions::UpdateCompletion` runs `COMPLETERS` when no
    # completer was asked for explicitly.
    AUTOCOMPLETE = Option(Bool).new("autocomplete", true)

    # The words `Completers::Words` always offers.
    STATIC_WORDS = Option(Indexable(String)).new("static_words", ([] of String).as(Indexable(String)))

    # The token `Actions::ToggleComment` starts line comments with.
    COMMENT_LINE = Option(String).new("comment_line", "#")

    # The token `Actions::ToggleComment` starts block comments with, or
    # `""` when the language has none.
    COMMENT_BLOCK_BEGIN = Option(String).new("comment_block_begin", "")

    # The token `Actions::ToggleComment` ends block comments with, or `""`
    # when the language has none.
    COMMENT_BLOCK_END = Option(String).new("comment_block_end", "")

    # The pattern of the hook groups that do not run, or `nil` to run all
    # groups.
    #
    # Handlers outside a group always run.
    DISABLED_HOOKS = Option(Pattern?).new("disabled_hooks", nil)
  end
end
