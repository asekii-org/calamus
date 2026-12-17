module Calamus
  # The editor a directory of query files was written for, which decides
  # how its files combine and what their captures mean.
  enum QueryConvention
    # nvim-treesitter: a file starting with `; extends` adds to the first
    # file found without it, and a later highlight pattern wins.
    Nvim

    # Helix: the first file found is used, and an earlier highlight pattern
    # wins.
    Helix
  end

  # A directory of tree-sitter queries, holding `<language>/<kind>.scm`
  # files written for *convention*.
  record QueryDirectory, path : String, convention : QueryConvention = QueryConvention::Nvim

  # The kinds of query files a `SyntaxLanguage` reads.
  enum QueryKind
    Highlights
    Injections
    Locals
    Textobjects
    Indents
    Folds
    Tags
    Diagnostics

    # Returns the query file's name, such as `"highlights.scm"`.
    def file_name : String
      "#{to_s.downcase}.scm"
    end
  end

  # A query of one `QueryKind` for a `SyntaxLanguage`, with its capture
  # names translated to one set.
  #
  # Capture names follow nvim-treesitter: Helix highlight names such as
  # `constant.numeric` read as `number`, older nvim names such as `field`
  # as `variable.member`, text objects `function.around`/`function.inside`
  # as `function.outer`/`function.inner`, and old locals and injection names
  # (`definition.var`, `content`) as `local.definition.var` and
  # `injection.content`. Captures starting with `_` and the nvim-only
  # `spell`, `nospell` and `conceal` are dropped.
  class LanguageQuery
    getter kind : QueryKind

    # Returns the convention of the file the query was read from.
    getter convention : QueryConvention

    getter query : SyntaxQuery

    @names : Hash(String, String?)

    # :nodoc:
    def initialize(@kind : QueryKind, @convention : QueryConvention, @query : SyntaxQuery)
      @names = @query.capture_names.to_h { |name| {name, LanguageQuery.translate(@kind, @convention, name)} }
    end

    # Returns the translated name of capture *name*, or `nil` for a dropped
    # capture.
    def name(capture : String) : String?
      @names[capture]?
    end

    # Returns the translated form of capture name *name*, which need not be
    # one of the query's captures (a `#make-range!` name), or `nil` for a
    # dropped name.
    protected def translate(name : String) : String?
      @names.fetch(name) { LanguageQuery.translate(@kind, @convention, name) }
    end

    # Yields the captures in *node* with their translated names, in text
    # order, limited to the nodes overlapping *lines* when given.
    def each_capture(node : SyntaxNode, lines : Range? = nil, & : SyntaxCapture ->) : Nil
      @query.each_capture(node, lines) do |capture|
        name = @names[capture.name]? || next
        yield SyntaxCapture.new(capture.node, name, capture.pattern)
      end
    end

    # Yields the matches in *node* with translated capture names, limited
    # to the nodes overlapping *lines* when given.
    def each_match(node : SyntaxNode, lines : Range? = nil, & : SyntaxMatch ->) : Nil
      @query.each_match(node, lines) do |match|
        captures = match.captures.compact_map do |capture|
          @names[capture.name]?.try { |name| SyntaxCapture.new(capture.node, name, capture.pattern) }
        end
        yield SyntaxMatch.new(match.pattern, captures)
      end
    end

    # Returns the `#set!` property *key* of *pattern*, reading old nvim
    # injection keys (`language`, `combined`) as their `injection.` forms.
    def property(pattern : Int, key : String) : String?
      properties = @query.properties(pattern)
      properties[key]? || PROPERTY_ALIASES[key]?.try { |old| properties[old]? }
    end

    # Returns whether *pattern* sets *key*, with or without a value.
    def property?(pattern : Int, key : String) : Bool
      !property(pattern, key).nil?
    end

    # Ranks capture *capture* (the query's own name) of *pattern* among
    # overlapping highlights: the higher rank wins. nvim ranks by `#set!
    # priority` (default 100) of the pattern or of that capture, then by
    # later pattern; Helix ranks earlier patterns higher.
    protected def rank(pattern : Int, capture : String) : {Int32, Int32}
      return {DEFAULT_PRIORITY, -pattern.to_i} if @convention.helix?
      priority = @query.properties(pattern, capture)["priority"]?.try(&.to_i?) || DEFAULT_PRIORITY
      {priority, pattern.to_i}
    end

    private DEFAULT_PRIORITY = 100

    private PROPERTY_ALIASES = {
      "injection.language"         => "language",
      "injection.combined"         => "combined",
      "injection.include-children" => "include-children",
    }

    private DROPPED = {"spell", "nospell", "conceal"}

    # Helix and pre-2024 nvim-treesitter highlight names and their current
    # nvim-treesitter counterparts, matched by the longest dotted prefix.
    # The two sets do not overlap, so query files mixing them read right.
    private HIGHLIGHTS = {
      "constant.numeric.float"      => "number.float",
      "constant.numeric"            => "number",
      "constant.builtin.boolean"    => "boolean",
      "constant.character.escape"   => "string.escape",
      "constant.character"          => "character",
      "variable.other.member"       => "variable.member",
      "variable.other"              => "variable",
      "keyword.control.conditional" => "keyword.conditional",
      "keyword.control.repeat"      => "keyword.repeat",
      "keyword.control.import"      => "keyword.import",
      "keyword.control.return"      => "keyword.return",
      "keyword.control.exception"   => "keyword.exception",
      "keyword.control"             => "keyword",
      "keyword.storage.type"        => "keyword.type",
      "keyword.storage.modifier"    => "keyword.modifier",
      "keyword.storage"             => "keyword",
      "namespace"                   => "module",
      "comment.block.documentation" => "comment.documentation",
      "comment.line.documentation"  => "comment.documentation",
      "comment.block"               => "comment",
      "comment.line"                => "comment",
      "markup.bold"                 => "markup.strong",
      "markup.heading.marker"       => "markup.heading",
      "markup.list.unnumbered"      => "markup.list",
      "markup.list.numbered"        => "markup.list",
      "markup.link.text"            => "markup.link.label",
      "markup.raw.inline"           => "markup.raw",
      "special"                     => "punctuation.special",
      "type.enum.variant"           => "constant",
      "function.special"            => "function.macro",
      "field"                       => "variable.member",
      "parameter"                   => "variable.parameter",
      "method"                      => "function.method",
      "float"                       => "number.float",
      "conditional"                 => "keyword.conditional",
      "repeat"                      => "keyword.repeat",
      "include"                     => "keyword.import",
      "exception"                   => "keyword.exception",
      "storageclass"                => "keyword.modifier",
      "define"                      => "keyword.directive.define",
      "preproc"                     => "keyword.directive",
      "debug"                       => "keyword.debug",
      "todo"                        => "comment.todo",
      "symbol"                      => "string.special.symbol",
      "string.regex"                => "string.regexp",
      "text.strong"                 => "markup.strong",
      "text.emphasis"               => "markup.italic",
      "text.strike"                 => "markup.strikethrough",
      "text.underline"              => "markup.underline",
      "text.title"                  => "markup.heading",
      "text.literal"                => "markup.raw",
      "text.quote"                  => "markup.quote",
      "text.uri"                    => "markup.link.url",
      "text.reference"              => "markup.link",
      "text.math"                   => "markup.math",
      "text.environment"            => "markup.environment",
      "text.todo"                   => "comment.todo",
      "text.note"                   => "comment.note",
      "text.warning"                => "comment.warning",
      "text.danger"                 => "comment.error",
      "text.diff.add"               => "diff.plus",
      "text.diff.delete"            => "diff.minus",
    }

    private LEGACY_LOCALS = {"scope" => "local.scope", "definition" => "local.definition", "reference" => "local.reference"}

    private LEGACY_INJECTIONS = {"language" => "injection.language", "content" => "injection.content"}

    private TEXTOBJECT_SUFFIXES = {"around" => "outer", "inside" => "inner", "outer" => "outer", "inner" => "inner"}

    private LEGACY_INDENTS = {
      "indent" => "indent.begin", "indent_end" => "indent.end", "aligned_indent" => "indent.align",
      "auto" => "indent.auto", "branch" => "indent.branch", "dedent" => "indent.dedent",
      "ignore" => "indent.ignore", "zero_indent" => "indent.zero",
    }

    protected def self.translate(kind : QueryKind, convention : QueryConvention, name : String) : String?
      return if name.starts_with?('_') || DROPPED.includes?(name)
      case kind
      when .highlights?
        rename(name, HIGHLIGHTS)
      when .locals?
        rename(name, LEGACY_LOCALS)
      when .injections?
        rename(name, LEGACY_INJECTIONS)
      when .indents?
        convention.nvim? ? LEGACY_INDENTS.fetch(name, name) : name
      when .textobjects?
        dot = name.rindex('.') || return
        suffix = TEXTOBJECT_SUFFIXES[name[dot + 1..]]? || return
        "#{name[0, dot]}.#{suffix}"
      else
        name
      end
    end

    # Replaces the longest dotted prefix of *name* found in *table*.
    private def self.rename(name : String, table : Hash(String, String)) : String
      prefix = name
      loop do
        if replacement = table[prefix]?
          return replacement + name[prefix.size..]
        end
        dot = prefix.rindex('.') || return name
        prefix = prefix[0, dot]
      end
    end
  end

  # A tree-sitter grammar and the query files read for it.
  #
  # `.[]?` loads a language by name: the grammar `libtree-sitter-<name>`
  # from `TreeSitter::Language.directories` and its queries from
  # `.directories`. `.register` adds languages made by hand, such as a
  # grammar under another name.
  #
  # ```
  # json = Calamus::SyntaxLanguage["json"]
  # json.query(:highlights) # => the highlight query, or nil without one
  # ```
  class SyntaxLanguage
    # Matches a query keeps in progress at once.
    private MATCH_LIMIT = 256

    # Returns the query directories searched, in order, by languages that
    # `.[]?` loads.
    #
    # Defaults to the tree-sitter and nvim-treesitter directories under
    # `$XDG_DATA_HOME` (or `~/.local/share`) and `/usr/share/nvim/runtime`,
    # then Helix's runtimes under `$XDG_CONFIG_HOME` (or `~/.config`),
    # `/usr/lib64`, `/usr/lib` and `/usr/share`. Changes reach languages
    # loaded afterwards.
    class_property directories : Array(QueryDirectory) = default_directories

    # Returns the tree-sitter language configurations (`tree-sitter.json`
    # entries) whose `injection-regex` maps the names injections use, such
    # as `js` or `sh`, to languages; empty by default.
    #
    # ```
    # Calamus::SyntaxLanguage.configurations = TreeSitter::LanguageConfiguration.load("tree-sitter-javascript")
    # ```
    class_property configurations : Array(TreeSitter::LanguageConfiguration) = [] of TreeSitter::LanguageConfiguration

    @@languages = {} of String => SyntaxLanguage?

    getter name : String
    getter grammar : TreeSitter::Language

    # Returns the query directories this language reads.
    getter directories : Array(QueryDirectory)

    @queries = {} of QueryKind => LanguageQuery | TreeSitter::QueryError | Nil
    @tags : TreeSitter::TagsConfiguration | TreeSitter::QueryError | Nil | Bool = false

    # Creates the language *name* of *grammar*, reading its queries from
    # *directories*.
    def initialize(@name : String, @grammar : TreeSitter::Language,
                   @directories : Array(QueryDirectory) = SyntaxLanguage.directories.dup)
    end

    # Returns the language registered or loadable as *name*, or `nil` when
    # no grammar of that name is installed.
    def self.[]?(name : String) : SyntaxLanguage?
      @@languages.put_if_absent(name) do
        TreeSitter::Language.find(name).try { SyntaxLanguage.new(name, TreeSitter::Language.load(name)) }
      end
    end

    # Returns the language *name*. Raises `KeyError` when no grammar of that
    # name is installed.
    def self.[](name : String) : SyntaxLanguage
      self[name]? || raise KeyError.new("no tree-sitter grammar for language '#{name}'")
    end

    # Returns the language an injection names *name* (`"JavaScript"`,
    # `"js"`): the one of the first of `.configurations` whose
    # `injection-regex` matches it, lowercased, else the one called *name*,
    # lowercased. Returns `nil` when neither has a grammar.
    def self.for_injection(name : String) : SyntaxLanguage?
      name = name.strip.downcase
      TreeSitter::LanguageConfiguration.for_injection(configurations, name).try { |config| self[config.name]? } ||
        self[name]?
    end

    # Makes *language* the language found as *name*, its own name by
    # default.
    def self.register(language : SyntaxLanguage, name : String = language.name) : SyntaxLanguage
      @@languages[name] = language
    end

    # Forgets the language found as *name*, so that the next `.[]?` loads
    # it again.
    def self.unregister(name : String) : Nil
      @@languages.delete(name)
    end

    # Returns the query of *kind*, compiled on first use, or `nil` when
    # no directory holds one. Raises `TreeSitter::QueryError` when the
    # query files do not compile for the grammar, and `TreeSitter::Error`
    # when one cannot be read.
    #
    # The first directory holding the query decides its `QueryConvention`;
    # only directories of that convention are read. A query combines the
    # files found: see `QueryConvention` and the `; inherits: a,b` lines
    # that prepend other languages' queries (`(a)` only when reading this
    # language, not when another language inherits it).
    #
    # The query keeps at most 256 matches in progress, as in Neovim and
    # Helix, so a pathological pattern cannot stall the editor: see
    # `SyntaxQuery#match_limit`.
    def query(kind : QueryKind) : LanguageQuery?
      result = @queries.put_if_absent(kind) { compile(kind) }
      raise result if result.is_a?(TreeSitter::QueryError)
      result
    end

    # Returns the tags configuration of the language's `tags.scm` (with its
    # `locals.scm`), or `nil` when no directory holds a tags query. Raises
    # `TreeSitter::QueryError` when the files do not compile.
    def tags : TreeSitter::TagsConfiguration?
      if (result = @tags).is_a?(Bool)
        result = @tags = begin
          query_source(:tags).try do |source, _|
            TreeSitter::TagsConfiguration.new(@grammar, source, query_source(:locals).try(&.[0]) || "")
          end
        rescue error : TreeSitter::QueryError
          error
        end
      end
      raise result if result.is_a?(TreeSitter::QueryError)
      result
    end

    # Installs the prebuilt grammars and queries *names* from the
    # treesitter release matching the shard, into the directories
    # `TreeSitter::Language.directories` and `.directories` read by default,
    # and returns their states. Languages already loaded under those names
    # load again on next use.
    #
    # Raises `TreeSitter::GrammarPacks::Error` when the release index
    # cannot be read or a name is not released for this platform.
    def self.install(*names : String, force : Bool = false) : Array(TreeSitter::GrammarPacks::Status)
      statuses = TreeSitter::GrammarPacks::Installer.new.install(names.to_a, force: force)
      statuses.each { |status| unregister(status.name) }
      statuses
    end

    # Returns the combined source of the query of *kind* and the convention
    # it follows, or `nil` when no directory holds one.
    def query_source(kind : QueryKind) : {String, QueryConvention}?
      file = kind.file_name
      first = @directories.find { |directory| File.file?(File.join(directory.path, @name, file)) } || return
      convention = first.convention
      paths = @directories.compact_map { |directory| directory.path if directory.convention == convention }
      TreeSitter::Queries.read(@name, kind.to_s.downcase, paths).try { |source| {source, convention} }
    end

    def to_s(io : IO) : Nil
      io << @name
    end

    def inspect(io : IO) : Nil
      io << "SyntaxLanguage(" << @name << ')'
    end

    private def compile(kind : QueryKind) : LanguageQuery | TreeSitter::QueryError | Nil
      source, convention = query_source(kind) || return
      query = SyntaxQuery.new(@grammar, source)
      query.match_limit = MATCH_LIMIT
      LanguageQuery.new(kind, convention, query)
    rescue error : TreeSitter::QueryError
      error
    end

    private def self.default_directories : Array(QueryDirectory)
      data = base_directory("XDG_DATA_HOME", ".local/share")
      config = base_directory("XDG_CONFIG_HOME", ".config")
      [
        QueryDirectory.new(File.join(data, "tree-sitter", "queries")),
        QueryDirectory.new(File.join(data, "nvim", "site", "queries")),
        QueryDirectory.new(File.join(data, "nvim", "lazy", "nvim-treesitter", "queries")),
        QueryDirectory.new(File.join(data, "nvim", "lazy", "nvim-treesitter-textobjects", "queries")),
        QueryDirectory.new("/usr/share/nvim/runtime/queries"),
        QueryDirectory.new(File.join(config, "helix", "runtime", "queries"), :helix),
        QueryDirectory.new("/usr/lib64/helix/runtime/queries", :helix),
        QueryDirectory.new("/usr/lib/helix/runtime/queries", :helix),
        QueryDirectory.new("/usr/share/helix/runtime/queries", :helix),
      ]
    end

    private def self.base_directory(variable : String, fallback : String) : String
      ENV[variable]?.presence.try { |path| return path if Path[path].absolute? }
      File.join(Path.home.to_s, fallback)
    end
  end
end
