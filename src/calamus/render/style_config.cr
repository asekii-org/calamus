module Calamus::Markdown
  # The look of one element: affixes, colors, attributes and a format template. Unset fields inherit from the
  # enclosing element.
  struct StylePrimitive
    GO_NAME = "ansi.StylePrimitive"

    GoJSON.go_struct(
      block_prefix: String, block_suffix: String, prefix: String, suffix: String,
      color: String?, background_color: String?,
      underline: Bool?, bold: Bool?, upper: Bool?, lower: Bool?, title: Bool?, italic: Bool?,
      crossed_out: Bool?, faint: Bool?, conceal: Bool?, inverse: Bool?, blink: Bool?,
      format: String,
    )

    # Returns *child* with the attributes it leaves unset taken from `self`; with *to_block*, its affixes too.
    def cascade(child : StylePrimitive, to_block : Bool) : StylePrimitive
      s = child
      {% for name in %w(color background_color underline bold upper lower title italic crossed_out faint conceal inverse blink) %}
        s.{{name.id}} = @{{name.id}} if s.{{name.id}}.nil?
      {% end %}
      if to_block
        {% for name in %w(block_prefix block_suffix prefix suffix) %}
          s.{{name.id}} = @{{name.id}} if s.{{name.id}}.empty?
        {% end %}
      end
      s
    end
  end

  # The look of a block element: a primitive plus indentation and margin.
  struct StyleBlock
    GO_NAME = "ansi.StyleBlock"

    GoJSON.go_struct(embedded: primitive, indent: UInt64?, indent_token: String?, margin: UInt64?)

    # The embedded primitive style.
    property primitive : StylePrimitive = StylePrimitive.new

    def initialize(@primitive : StylePrimitive = StylePrimitive.new)
    end

    # Returns *child* cascaded under `self` (see `StylePrimitive#cascade`), keeping its own indentation and
    # margin; with *to_block*, the indentation and margin of `self` stand unless *child* sets an indentation.
    def cascade(child : StyleBlock, to_block : Bool) : StyleBlock
      s = child
      s.primitive = @primitive.cascade(child.primitive, to_block)
      if to_block
        s.indent ||= @indent
        s.margin = @margin
      end
      s
    end

    # Returns the columns the indentation and the margin take together.
    def indentation : Int32
      (@indent || 0_u64).to_i + (@margin || 0_u64).to_i
    end
  end

  # The look of a task list item and its check boxes.
  struct StyleTask
    GO_NAME = "ansi.StyleTask"

    GoJSON.go_struct(embedded: primitive, ticked: String, unticked: String)

    # The embedded primitive style.
    property primitive : StylePrimitive = StylePrimitive.new
  end

  # The look of a list and the indentation of nested lists.
  struct StyleList
    GO_NAME = "ansi.StyleList"

    GoJSON.go_struct(embedded: block, level_indent: UInt64)

    # The embedded block style.
    property block : StyleBlock = StyleBlock.new
  end

  # The look of a table and its separators.
  struct StyleTable
    GO_NAME = "ansi.StyleTable"

    GoJSON.go_struct(embedded: block, center_separator: String?, column_separator: String?, row_separator: String?)

    # The embedded block style.
    property block : StyleBlock = StyleBlock.new
  end

  # The token styles of highlighted code, keyed as chroma's token types.
  struct Chroma
    GO_NAME = "ansi.Chroma"

    GoJSON.go_struct(
      text: StylePrimitive, error: StylePrimitive, comment: StylePrimitive, comment_preproc: StylePrimitive,
      keyword: StylePrimitive, keyword_reserved: StylePrimitive, keyword_namespace: StylePrimitive,
      keyword_type: StylePrimitive, operator: StylePrimitive, punctuation: StylePrimitive, name: StylePrimitive,
      name_builtin: StylePrimitive, name_tag: StylePrimitive, name_attribute: StylePrimitive,
      name_class: StylePrimitive, name_constant: StylePrimitive, name_decorator: StylePrimitive,
      name_exception: StylePrimitive, name_function: StylePrimitive, name_other: StylePrimitive,
      literal: StylePrimitive, literal_number: StylePrimitive, literal_date: StylePrimitive,
      literal_string: StylePrimitive, literal_string_escape: StylePrimitive, generic_deleted: StylePrimitive,
      generic_emph: StylePrimitive, generic_inserted: StylePrimitive, generic_strong: StylePrimitive,
      generic_subheading: StylePrimitive, background: StylePrimitive,
    )
  end

  # The look of a code block: a block style plus a chroma theme name or token styles.
  struct StyleCodeBlock
    GO_NAME = "ansi.StyleCodeBlock"

    GoJSON.go_struct(embedded: block, theme: String, chroma: Chroma?)

    # The embedded block style.
    property block : StyleBlock = StyleBlock.new
  end

  # A complete markdown theme, as glamour's JSON style files describe it.
  struct StyleConfig
    GO_NAME = "ansi.StyleConfig"

    GoJSON.go_struct(
      document: StyleBlock, block_quote: StyleBlock, paragraph: StyleBlock, list: StyleList,
      heading: StyleBlock, h1: StyleBlock, h2: StyleBlock, h3: StyleBlock, h4: StyleBlock, h5: StyleBlock,
      h6: StyleBlock, text: StylePrimitive, strikethrough: StylePrimitive, emph: StylePrimitive,
      strong: StylePrimitive, hr: StylePrimitive, item: StylePrimitive, enumeration: StylePrimitive,
      task: StyleTask, link: StylePrimitive, link_text: StylePrimitive, image: StylePrimitive,
      image_text: StylePrimitive, code: StyleBlock, code_block: StyleCodeBlock, table: StyleTable,
      definition_list: StyleBlock, definition_term: StylePrimitive, definition_description: StylePrimitive,
      html_block: StyleBlock, html_span: StyleBlock,
    )

    # The bundled themes by name; `notty` is the ASCII theme.
    BUILTIN = {
      "ascii"       => {{ read_file("#{__DIR__}/styles/ascii.json") }},
      "dark"        => {{ read_file("#{__DIR__}/styles/dark.json") }},
      "dracula"     => {{ read_file("#{__DIR__}/styles/dracula.json") }},
      "light"       => {{ read_file("#{__DIR__}/styles/light.json") }},
      "notty"       => {{ read_file("#{__DIR__}/styles/ascii.json") }},
      "pink"        => {{ read_file("#{__DIR__}/styles/pink.json") }},
      "tokyo-night" => {{ read_file("#{__DIR__}/styles/tokyo-night.json") }},
    }

    # Returns the bundled theme *name*, or the theme in the JSON file at path *name*.
    #
    # Raises `Calamus::Error` with glamour's message when the file cannot be read or decoded.
    def self.load(name : String) : StyleConfig
      json = BUILTIN[name]? || read(name)
      parse(json)
    end

    # Returns the theme *json* describes.
    #
    # Raises `Calamus::Error` with Go's `encoding/json` message for invalid JSON or mismatched types.
    def self.parse(json : String) : StyleConfig
      GoJSON.validate(json)
      config = StyleConfig.new
      value = GoJSON.parse(json)
      case value
      when GoJSON::Object
        dec = GoJSON::Decoder.new
        config.decode_object(value, dec)
        dec.error.try { |message| raise Calamus::Error.new(message) }
      when Nil
      else
        raise Calamus::Error.new("json: cannot unmarshal #{GoJSON.kind(value)} into Go value of type ansi.StyleConfig")
      end
      config
    end

    private def self.read(path : String) : String
      File.read(path)
    rescue ex : File::NotFoundError
      raise Calamus::Error.new("glamour: error reading file: open #{path}: no such file or directory")
    rescue ex : File::AccessDeniedError
      raise Calamus::Error.new("glamour: error reading file: open #{path}: permission denied")
    rescue ex : IO::Error
      if File.directory?(path)
        raise Calamus::Error.new("glamour: error reading file: read #{path}: is a directory")
      end
      raise Calamus::Error.new("glamour: error reading file: #{ex.message}")
    end
  end
end
