require "treesitter"

module Calamus::Markdown
  # Highlights code blocks the way glamour drives chroma's `terminal256` formatter, with tree-sitter in place
  # of chroma's lexers: captures map onto chroma token types, which a theme built from a style's
  # `code_block.chroma` colors. :nodoc:
  class Highlighter
    # chroma's token types used here.
    BACKGROUND            =   -1
    ERROR                 =  -11
    KEYWORD               = 1000
    KEYWORD_CONSTANT      = 1001
    KEYWORD_DECLARATION   = 1002
    KEYWORD_NAMESPACE     = 1003
    KEYWORD_RESERVED      = 1005
    KEYWORD_TYPE          = 1006
    NAME                  = 2000
    NAME_ATTRIBUTE        = 2001
    NAME_CLASS            = 2002
    NAME_CONSTANT         = 2003
    NAME_DECORATOR        = 2004
    NAME_EXCEPTION        = 2006
    NAME_LABEL            = 2008
    NAME_NAMESPACE        = 2009
    NAME_OTHER            = 2011
    NAME_TAG              = 2014
    NAME_BUILTIN          = 2100
    NAME_BUILTIN_PSEUDO   = 2101
    NAME_FUNCTION         = 2300
    NAME_FUNCTION_MAGIC   = 2301
    LITERAL               = 3000
    LITERAL_DATE          = 3001
    LITERAL_STRING        = 3100
    LITERAL_STRING_CHAR   = 3105
    LITERAL_STRING_DOC    = 3107
    LITERAL_STRING_ESCAPE = 3109
    LITERAL_STRING_OTHER  = 3113
    LITERAL_STRING_REGEX  = 3114
    LITERAL_STRING_SYMBOL = 3116
    LITERAL_NUMBER        = 3200
    LITERAL_NUMBER_FLOAT  = 3202
    OPERATOR              = 4000
    OPERATOR_WORD         = 4001
    PUNCTUATION           = 5000
    COMMENT               = 6000
    COMMENT_SPECIAL       = 6004
    COMMENT_PREPROC       = 6100
    GENERIC_DELETED       = 7001
    GENERIC_EMPH          = 7002
    GENERIC_HEADING       = 7004
    GENERIC_INSERTED      = 7005
    GENERIC_STRONG        = 7008
    GENERIC_SUBHEADING    = 7009
    TEXT                  = 8000

    # Tree-sitter capture names and the chroma token type each stands for. A capture takes the entry with the
    # most dot-separated parts it contains.
    CAPTURES = {
      "attribute"             => NAME_DECORATOR,
      "boolean"               => KEYWORD_CONSTANT,
      "character"             => LITERAL_STRING_CHAR,
      "character.special"     => LITERAL_STRING_ESCAPE,
      "comment"               => COMMENT,
      "comment.documentation" => COMMENT_SPECIAL,
      "constant"              => NAME_CONSTANT,
      "constant.builtin"      => KEYWORD_CONSTANT,
      "constructor"           => NAME_CLASS,
      "diff.delta"            => GENERIC_SUBHEADING,
      "diff.minus"            => GENERIC_DELETED,
      "diff.plus"             => GENERIC_INSERTED,
      "error"                 => ERROR,
      "exception"             => NAME_EXCEPTION,
      "function"              => NAME_FUNCTION,
      "function.builtin"      => NAME_BUILTIN,
      "function.macro"        => NAME_FUNCTION_MAGIC,
      "keyword"               => KEYWORD,
      "keyword.directive"     => COMMENT_PREPROC,
      "keyword.function"      => KEYWORD_DECLARATION,
      "keyword.import"        => KEYWORD_NAMESPACE,
      "keyword.operator"      => OPERATOR_WORD,
      "keyword.storage"       => KEYWORD_DECLARATION,
      "keyword.type"          => KEYWORD_DECLARATION,
      "label"                 => NAME_LABEL,
      "markup.heading"        => GENERIC_HEADING,
      "markup.italic"         => GENERIC_EMPH,
      "markup.strong"         => GENERIC_STRONG,
      "module"                => NAME_NAMESPACE,
      "namespace"             => NAME_NAMESPACE,
      "number"                => LITERAL_NUMBER,
      "number.float"          => LITERAL_NUMBER_FLOAT,
      "operator"              => OPERATOR,
      "property"              => NAME_OTHER,
      "punctuation"           => PUNCTUATION,
      "string"                => LITERAL_STRING,
      "string.documentation"  => LITERAL_STRING_DOC,
      "string.escape"         => LITERAL_STRING_ESCAPE,
      "string.regexp"         => LITERAL_STRING_REGEX,
      "string.special"        => LITERAL_STRING_OTHER,
      "string.special.symbol" => LITERAL_STRING_SYMBOL,
      "tag"                   => NAME_TAG,
      "tag.attribute"         => NAME_ATTRIBUTE,
      "tag.delimiter"         => PUNCTUATION,
      "type"                  => NAME_CLASS,
      "type.builtin"          => KEYWORD_TYPE,
      "variable"              => NAME,
      "variable.builtin"      => NAME_BUILTIN_PSEUDO,
      "variable.member"       => NAME_OTHER,
    }

    # Fence languages that name a grammar differently.
    ALIASES = {
      "c#" => "c_sharp", "c++" => "cpp", "cc" => "cpp", "cjs" => "javascript", "cr" => "crystal",
      "cs" => "c_sharp", "csharp" => "c_sharp", "cxx" => "cpp", "docker" => "dockerfile", "el" => "elisp",
      "emacs-lisp" => "elisp", "erl" => "erlang", "ex" => "elixir", "exs" => "elixir", "golang" => "go",
      "h" => "c", "hcl" => "hcl", "hpp" => "cpp", "hs" => "haskell", "htm" => "html", "jl" => "julia",
      "js" => "javascript", "jsonc" => "json", "jsx" => "javascript", "kt" => "kotlin", "kts" => "kotlin",
      "makefile" => "make", "md" => "markdown", "mjs" => "javascript", "ml" => "ocaml", "objc" => "objc",
      "pl" => "perl", "ps1" => "powershell", "py" => "python", "py3" => "python", "rb" => "ruby",
      "rs" => "rust", "sh" => "bash", "shell" => "bash", "console" => "bash", "tf" => "terraform",
      "ts" => "typescript", "yml" => "yaml", "zsh" => "bash", "ksh" => "bash", "vim" => "vim",
    }

    # The palette index chroma maps each `0xRRGGBB` color to; a color listed twice keeps its last index.
    INDEX = (0...256).to_h do |i|
      r, g, b = Color::Palette.rgb(i)
      {(r << 16) | (g << 8) | b, i}
    end

    CAPTURE_NAMES = CAPTURES.keys
    CAPTURE_TYPES = CAPTURES.values

    # The loaded grammars by language name, shared because loading one takes tens of milliseconds.
    @@configs = {} of String => TreeSitter::HighlightConfiguration?

    # One chroma style entry: colors as `0xRRGGBB` (`nil` when unset) and tri-state attributes.
    private record Entry, color : Int32? = nil, background : Int32? = nil, bold : Bool? = nil,
      italic : Bool? = nil, underline : Bool? = nil

    @theme = {} of Int32 => String

    # Builds the theme glamour registers as `charm` from *chroma*.
    def initialize(chroma : Chroma)
      entries = {
        TEXT => chroma.text, ERROR => chroma.error, COMMENT => chroma.comment,
        COMMENT_PREPROC => chroma.comment_preproc, KEYWORD => chroma.keyword,
        KEYWORD_RESERVED => chroma.keyword_reserved, KEYWORD_NAMESPACE => chroma.keyword_namespace,
        KEYWORD_TYPE => chroma.keyword_type, OPERATOR => chroma.operator, PUNCTUATION => chroma.punctuation,
        NAME => chroma.name, NAME_BUILTIN => chroma.name_builtin, NAME_TAG => chroma.name_tag,
        NAME_ATTRIBUTE => chroma.name_attribute, NAME_CLASS => chroma.name_class,
        NAME_CONSTANT => chroma.name_constant, NAME_DECORATOR => chroma.name_decorator,
        NAME_EXCEPTION => chroma.name_exception, NAME_FUNCTION => chroma.name_function,
        NAME_OTHER => chroma.name_other, LITERAL => chroma.literal, LITERAL_NUMBER => chroma.literal_number,
        LITERAL_DATE => chroma.literal_date, LITERAL_STRING => chroma.literal_string,
        LITERAL_STRING_ESCAPE => chroma.literal_string_escape, GENERIC_DELETED => chroma.generic_deleted,
        GENERIC_EMPH => chroma.generic_emph, GENERIC_INSERTED => chroma.generic_inserted,
        GENERIC_STRONG => chroma.generic_strong, GENERIC_SUBHEADING => chroma.generic_subheading,
        BACKGROUND => chroma.background,
      }.transform_values { |style| Highlighter.entry(style) }
      background = entries[BACKGROUND]
      entries[BACKGROUND] = background.copy_with(background: nil)
      entries.each_key do |type|
        @theme[type] = escape(inherit(entries, type))
      end
    end

    # Writes *code*, highlighted as *language*, as chroma's `quick.Highlight` would.
    def highlight(io : IO, code : String, language : String) : Nil
      tokens = tokens(code, language)
      tokens.each { |(type, text)| write_token(io, format(type), text) }
    end

    # Returns *code* as coalesced `{type, text}` tokens; code in a language without a grammar is one text token.
    def tokens(code : String, language : String) : Array({Int32, String})
      config = config(language)
      return [{TEXT, code}] unless config
      events = TreeSitter::Highlighter.new.highlight(config, code) { |name| config(name) }
      tokens = [] of {Int32, String}
      stack = [] of Int32
      events.each do |event|
        case event
        when TreeSitter::Highlighter::Start
          stack << event.highlight
        when TreeSitter::Highlighter::End
          stack.pop?
        when TreeSitter::Highlighter::Text
          next if event.end_byte <= event.start_byte
          type = stack.last?.try { |index| CAPTURE_TYPES[index] } || TEXT
          text = code.byte_slice(event.start_byte, event.end_byte - event.start_byte)
          if (last = tokens.last?) && last[0] == type
            tokens[-1] = {type, last[1] + text}
          else
            tokens << {type, text}
          end
        end
      end
      tokens
    rescue
      [{TEXT, code}]
    end

    # Returns the escape sequence that starts text of the syntax capture *name*,
    # such as `"function.method"`, or an empty string when the theme leaves it
    # plain. A name the theme lacks uses its longest known dotted prefix.
    def capture(name : String) : String
      loop do
        if type = CAPTURES[name]?
          return format(type)
        end
        return "" unless dot = name.rindex('.')
        name = name[0...dot]
      end
    end

    private def config(language : String) : TreeSitter::HighlightConfiguration?
      name = language.downcase
      name = ALIASES.fetch(name, name)
      return nil if name.empty? || !name.each_char.all? { |c| c.ascii_alphanumeric? || c.in?('_', '-') }
      @@configs.fetch(name) do
        @@configs[name] = begin
          TreeSitter::HighlightConfiguration.load(name, CAPTURE_NAMES)
        rescue
          nil
        end
      end
    end

    private def format(type : Int32) : String
      @theme[type]? || @theme[type // 100 * 100]? || @theme[type // 1000 * 1000]? || @theme[TEXT]? ||
        @theme[BACKGROUND]? || ""
    end

    private def write_token(io : IO, format : String, text : String) : Nil
      if format.empty?
        io << text
        return
      end
      last = 0
      text.scan(/\r?\n/) do |m|
        io << format << text.byte_slice(last, m.byte_begin(0) - last) << "\e[0m" << m[0]
        last = m.byte_end(0)
      end
      io << format << text.byte_slice(last, text.bytesize - last) << "\e[0m" if last < text.bytesize
    end

    # chroma's `Style.Get`: the entry of *type* completed from its subcategory, category, `Text` and the
    # background.
    private def inherit(entries : Hash(Int32, Entry), type : Int32) : Entry
      result = entries.fetch(type, Entry.new)
      {type // 100 * 100, type // 1000 * 1000, TEXT, BACKGROUND}.each do |ancestor_type|
        ancestor = entries.fetch(ancestor_type, Entry.new)
        result = result.copy_with(
          color: result.color || ancestor.color,
          background: result.background || ancestor.background,
          bold: result.bold.nil? ? ancestor.bold : result.bold,
          italic: result.italic.nil? ? ancestor.italic : result.italic,
          underline: result.underline.nil? ? ancestor.underline : result.underline,
        )
      end
      result
    end

    private def escape(entry : Entry) : String
      String.build do |io|
        io << "\e[1m" if entry.bold
        io << "\e[4m" if entry.underline
        io << "\e[3m" if entry.italic
        entry.color.try { |c| io << "\e[38;5;" << closest(c) << 'm' }
        entry.background.try { |c| io << "\e[48;5;" << closest(c) << 'm' }
      end
    end

    # Returns the palette index nearest to *rgb* by chroma's weighted distance.
    private def closest(rgb : Int32) : Int32
      best = 0
      best_distance = Float64::MAX
      INDEX.each do |color, index|
        distance = Highlighter.distance(color, rgb)
        if distance < best_distance
          best_distance = distance
          best = index
        end
      end
      best
    end

    # :nodoc:
    def self.distance(a : Int32, b : Int32) : Float64
      ar, ag, ab = (a >> 16).to_i64, ((a >> 8) & 0xff).to_i64, (a & 0xff).to_i64
      br, bg, bb = (b >> 16).to_i64, ((b >> 8) & 0xff).to_i64, (b & 0xff).to_i64
      rmean = (ar + br) // 2
      r = ar - br
      g = ag - bg
      bl = ab - bb
      Math.sqrt(((((512 + rmean) * r * r) >> 8) + 4 * g * g + (((767 - rmean) * bl * bl) >> 8)).to_f)
    end

    # Returns the chroma entry glamour's `chromaStyle` produces for *style*: its color, background, italic,
    # bold and underline, colors read as chroma reads `#rgb` and `#rrggbb`.
    protected def self.entry(style : StylePrimitive) : Entry
      Entry.new(
        color: style.color.try { |c| colour(c) },
        background: style.background_color.try { |c| colour(c) },
        bold: style.bold ? true : nil,
        italic: style.italic ? true : nil,
        underline: style.underline ? true : nil,
      )
    end

    private def self.colour(s : String) : Int32?
      return nil unless s.starts_with?('#')
      hex = s[1..]
      hex = hex.each_char.join { |c| "#{c}#{c}" } if hex.size == 3
      value = hex.to_i?(16, prefix: false) || return nil
      value <= 0xffffff ? value : nil
    end
  end
end
