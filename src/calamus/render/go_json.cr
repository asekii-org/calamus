module Calamus::Markdown
  # Decodes JSON as Go's `encoding/json` does, with its error messages: syntax errors from the whole document
  # come first, then the first type mismatch. Object keys match struct fields without regard to case.
  module GoJSON
    # A JSON number, kept as its literal so errors can quote it.
    record Number, literal : String

    # A JSON object, its members in document order.
    class Object
      getter members = [] of {String, Value}
    end

    alias Value = Nil | Bool | String | Number | Array(Value) | Object

    # Raises `Calamus::Error` with Go's syntax error message unless *src* is one valid JSON value.
    def self.validate(src : String) : Nil
      Scanner.new(src.to_slice).run
    end

    # Returns the value *src* holds; *src* must be valid (see `.validate`).
    def self.parse(src : String) : Value
      Reader.new(src.to_slice).value
    end

    # Returns Go's name for the kind of *value* in an `UnmarshalTypeError`.
    def self.kind(value : Value) : String
      case value
      in Nil    then "null"
      in Bool   then "bool"
      in String then "string"
      in Number then "number"
      in Array  then "array"
      in Object then "object"
      end
    end

    # A port of Go's `encoding/json` scanner state machine, for its syntax error messages.
    private class Scanner
      enum Parse
        ObjectKey
        ObjectValue
        ArrayValue
      end

      @stack = [] of Parse
      @state : Proc(UInt8, Nil)
      @end_top = false

      def initialize(@bytes : Bytes)
        @state = ->begin_value(UInt8)
      end

      def run : Nil
        @bytes.each { |c| @state.call(c) }
        eof
      end

      private def eof : Nil
        return if @end_top
        @state.call(' '.ord.to_u8)
        return if @end_top
        raise Calamus::Error.new("unexpected end of JSON input")
      end

      private def space?(c : UInt8) : Bool
        c == ' '.ord || c == '\t'.ord || c == '\r'.ord || c == '\n'.ord
      end

      private def fail(c : UInt8, context : String) : Nil
        raise Calamus::Error.new("invalid character #{quote_char(c)} #{context}")
      end

      private def quote_char(c : UInt8) : String
        return "'\\''" if c == '\''.ord
        return "'\"'" if c == '"'.ord
        "'#{escape(c)}'"
      end

      # Returns *c* escaped the way Go's `strconv.Quote` escapes the code point.
      private def escape(c : UInt8) : String
        case c
        when '\\'.ord         then "\\\\"
        when 0x07_u8          then "\\a"
        when 0x08_u8          then "\\b"
        when 0x09_u8          then "\\t"
        when 0x0a_u8          then "\\n"
        when 0x0b_u8          then "\\v"
        when 0x0c_u8          then "\\f"
        when 0x0d_u8          then "\\r"
        when .<(0x20), 0x7f   then "\\x%02x" % c
        when 0x80..0xa0, 0xad then "\\u%04x" % c
        else                       c.chr.to_s
        end
      end

      private def go(state : Proc(UInt8, Nil)) : Nil
        @state = state
      end

      private def begin_value_or_empty(c : UInt8) : Nil
        return if space?(c)
        if c == ']'.ord
          end_value(c)
        else
          begin_value(c)
        end
      end

      private def begin_value(c : UInt8) : Nil
        return if space?(c)
        case c
        when '{'.ord
          @stack << Parse::ObjectKey
          go(->begin_string_or_empty(UInt8))
        when '['.ord
          @stack << Parse::ArrayValue
          go(->begin_value_or_empty(UInt8))
        when '"'.ord          then go(->in_string(UInt8))
        when '-'.ord          then go(->neg(UInt8))
        when '0'.ord          then go(->zero(UInt8))
        when '1'.ord..'9'.ord then go(->digits(UInt8))
        when 't'.ord          then go(literal("true", 1))
        when 'f'.ord          then go(literal("false", 1))
        when 'n'.ord          then go(literal("null", 1))
        else                       fail(c, "looking for beginning of value")
        end
      end

      private def begin_string_or_empty(c : UInt8) : Nil
        return if space?(c)
        if c == '}'.ord
          @stack[-1] = Parse::ObjectValue
          end_value(c)
        else
          begin_string(c)
        end
      end

      private def begin_string(c : UInt8) : Nil
        return if space?(c)
        if c == '"'.ord
          go(->in_string(UInt8))
        else
          fail(c, "looking for beginning of object key string")
        end
      end

      private def end_value(c : UInt8) : Nil
        if @stack.empty?
          @end_top = true
          go(->end_top(UInt8))
          end_top(c)
          return
        end
        if space?(c)
          go(->end_value(UInt8))
          return
        end
        case @stack[-1]
        in .object_key?
          if c == ':'.ord
            @stack[-1] = Parse::ObjectValue
            go(->begin_value(UInt8))
          else
            fail(c, "after object key")
          end
        in .object_value?
          if c == ','.ord
            @stack[-1] = Parse::ObjectKey
            go(->begin_string(UInt8))
          elsif c == '}'.ord
            pop
          else
            fail(c, "after object key:value pair")
          end
        in .array_value?
          if c == ','.ord
            go(->begin_value(UInt8))
          elsif c == ']'.ord
            pop
          else
            fail(c, "after array element")
          end
        end
      end

      private def pop : Nil
        @stack.pop
        if @stack.empty?
          @end_top = true
          go(->end_top(UInt8))
        else
          go(->end_value(UInt8))
        end
      end

      private def end_top(c : UInt8) : Nil
        fail(c, "after top-level value") unless space?(c)
      end

      private def in_string(c : UInt8) : Nil
        if c == '"'.ord
          go(->end_value(UInt8))
        elsif c == '\\'.ord
          go(->in_string_escape(UInt8))
        elsif c < 0x20
          fail(c, "in string literal")
        end
      end

      private def in_string_escape(c : UInt8) : Nil
        case c
        when 'b'.ord, 'f'.ord, 'n'.ord, 'r'.ord, 't'.ord, '\\'.ord, '/'.ord, '"'.ord
          go(->in_string(UInt8))
        when 'u'.ord
          go(hex_escape(4))
        else
          fail(c, "in string escape code")
        end
      end

      private def hex_escape(left : Int32) : Proc(UInt8, Nil)
        ->(c : UInt8) do
          unless c.chr.hex?
            fail(c, "in \\u hexadecimal character escape")
            return
          end
          go(left == 1 ? ->in_string(UInt8) : hex_escape(left - 1))
        end
      end

      private def neg(c : UInt8) : Nil
        case c
        when '0'.ord          then go(->zero(UInt8))
        when '1'.ord..'9'.ord then go(->digits(UInt8))
        else                       fail(c, "in numeric literal")
        end
      end

      private def digits(c : UInt8) : Nil
        if c.chr.ascii_number?
          go(->digits(UInt8))
        else
          zero(c)
        end
      end

      private def zero(c : UInt8) : Nil
        case c
        when '.'.ord          then go(->dot(UInt8))
        when 'e'.ord, 'E'.ord then go(->exponent(UInt8))
        else                       end_value(c)
        end
      end

      private def dot(c : UInt8) : Nil
        if c.chr.ascii_number?
          go(->fraction(UInt8))
        else
          fail(c, "after decimal point in numeric literal")
        end
      end

      private def fraction(c : UInt8) : Nil
        if c.chr.ascii_number?
          go(->fraction(UInt8))
        elsif c == 'e'.ord || c == 'E'.ord
          go(->exponent(UInt8))
        else
          end_value(c)
        end
      end

      private def exponent(c : UInt8) : Nil
        if c == '+'.ord || c == '-'.ord
          go(->exponent_sign(UInt8))
        else
          exponent_sign(c)
        end
      end

      private def exponent_sign(c : UInt8) : Nil
        if c.chr.ascii_number?
          go(->exponent_digits(UInt8))
        else
          fail(c, "in exponent of numeric literal")
        end
      end

      private def exponent_digits(c : UInt8) : Nil
        if c.chr.ascii_number?
          go(->exponent_digits(UInt8))
        else
          end_value(c)
        end
      end

      private def literal(word : String, index : Int32) : Proc(UInt8, Nil)
        ->(c : UInt8) do
          expected = word.byte_at(index)
          unless c == expected
            fail(c, "in literal #{word} (expecting #{quote_char(expected)})")
            return
          end
          go(index + 1 == word.bytesize ? ->end_value(UInt8) : literal(word, index + 1))
        end
      end
    end

    # Reads a validated JSON document into `Value`s.
    private class Reader
      @pos = 0

      def initialize(@bytes : Bytes)
      end

      def value : Value
        skip_space
        case @bytes[@pos]
        when '{'.ord then object
        when '['.ord then array
        when '"'.ord then string
        when 't'.ord
          @pos += 4
          true
        when 'f'.ord
          @pos += 5
          false
        when 'n'.ord
          @pos += 4
          nil
        else number
        end
      end

      private def skip_space : Nil
        while @pos < @bytes.size && @bytes[@pos].in?(' '.ord, '\t'.ord, '\r'.ord, '\n'.ord)
          @pos += 1
        end
      end

      private def object : Object
        obj = Object.new
        @pos += 1
        skip_space
        if @bytes[@pos] == '}'.ord
          @pos += 1
          return obj
        end
        loop do
          skip_space
          key = string
          skip_space
          @pos += 1 # ':'
          obj.members << {key, value}
          skip_space
          closing = @bytes[@pos] == '}'.ord
          @pos += 1
          break if closing
        end
        obj
      end

      private def array : Array(Value)
        items = [] of Value
        @pos += 1
        skip_space
        if @bytes[@pos] == ']'.ord
          @pos += 1
          return items
        end
        loop do
          items << value
          skip_space
          closing = @bytes[@pos] == ']'.ord
          @pos += 1
          break if closing
        end
        items
      end

      private def number : Number
        start = @pos
        while @pos < @bytes.size && (@bytes[@pos].chr.ascii_number? || @bytes[@pos].in?('-'.ord, '+'.ord, '.'.ord, 'e'.ord, 'E'.ord))
          @pos += 1
        end
        Number.new(String.new(@bytes[start, @pos - start]))
      end

      private def string : String
        @pos += 1
        String.build do |io|
          loop do
            c = @bytes[@pos]
            if c == '"'.ord
              @pos += 1
              break
            elsif c == '\\'.ord
              escape(io)
            else
              start = @pos
              while @pos < @bytes.size && @bytes[@pos] != '"'.ord && @bytes[@pos] != '\\'.ord
                @pos += 1
              end
              io << String.new(@bytes[start, @pos - start]).scrub
            end
          end
        end
      end

      private def escape(io : IO) : Nil
        c = @bytes[@pos + 1]
        @pos += 2
        case c
        when 'b'.ord then io << '\b'
        when 'f'.ord then io << '\f'
        when 'n'.ord then io << '\n'
        when 'r'.ord then io << '\r'
        when 't'.ord then io << '\t'
        when 'u'.ord then io << unicode_escape
        else              io << c.chr
        end
      end

      private def hex4 : Int32
        n = String.new(@bytes[@pos, 4]).to_i(16)
        @pos += 4
        n
      end

      private def unicode_escape : Char
        r = hex4
        if 0xD800 <= r < 0xDC00
          if @pos + 6 <= @bytes.size && @bytes[@pos] == '\\'.ord && @bytes[@pos + 1] == 'u'.ord
            save = @pos
            @pos += 2
            low = hex4
            return ((r - 0xD800) * 0x400 + (low - 0xDC00) + 0x10000).chr if 0xDC00 <= low < 0xE000
            @pos = save
          end
          return Char::REPLACEMENT
        end
        return Char::REPLACEMENT if 0xDC00 <= r < 0xE000
        r.chr
      end
    end

    # Decodes `Value`s into Go-style structs, recording the first type mismatch as Go does.
    class Decoder
      getter error : String? = nil
      @path = [] of String

      # Runs the block with *name* appended to the field path.
      def field(name : String, &)
        @path << name
        yield
      ensure
        @path.pop
      end

      # Records a type mismatch of *value* (described as *what*) against the Go type *type*.
      def mismatch(what : String, type : String) : Nil
        @error ||= "json: cannot unmarshal #{what} into Go struct field StyleConfig.#{@path.join('.')} of type #{type}"
      end

      # Returns *value* as a string, `nil` for JSON null or a mismatch.
      def string(value : Value) : String?
        return value if value.is_a?(String)
        mismatch(GoJSON.kind(value), "string") unless value.nil?
        nil
      end

      # Returns *value* as a boolean, `nil` for JSON null or a mismatch.
      def bool(value : Value) : Bool?
        return value if value.is_a?(Bool)
        mismatch(GoJSON.kind(value), "bool") unless value.nil?
        nil
      end

      # Returns *value* as a Go `uint`, `nil` for JSON null or a mismatch.
      def uint(value : Value) : UInt64?
        case value
        when Number
          n = value.literal.to_u64?(whitespace: false, underscore: false, prefix: false, strict: true)
          n = nil if value.literal.starts_with?('+')
          mismatch("number #{value.literal}", "uint") unless n
          n
        when Nil then nil
        else
          mismatch(GoJSON.kind(value), "uint")
          nil
        end
      end

      # Returns *value* as an object to decode into the Go struct *type*, `nil` for JSON null or a mismatch.
      def object(value : Value, type : String) : Object?
        return value if value.is_a?(Object)
        mismatch(GoJSON.kind(value), type) unless value.nil?
        nil
      end
    end

    # Declares Go struct fields: a property per field and `#decode_field`, which matches a JSON key to a field
    # without regard to case and decodes the value into it. *embedded* names a field whose own fields are
    # promoted, as Go's embedded structs are.
    macro go_struct(embedded = nil, **fields)
      {% for name, type in fields %}
        {% if type.resolve.union? %}
          property {{name.id}} : {{type}} = nil
        {% elsif type.resolve == String %}
          property {{name.id}} : {{type}} = ""
        {% elsif type.resolve == UInt64 %}
          property {{name.id}} : {{type}} = 0_u64
        {% else %}
          property {{name.id}} : {{type}} = {{type}}.new
        {% end %}
      {% end %}

      # :nodoc:
      def decode_field(key : String, value : ::Calamus::Markdown::GoJSON::Value, dec : ::Calamus::Markdown::GoJSON::Decoder) : Bool
        {% for name, type in fields %}
          if key.compare({{name.id.stringify}}, case_insensitive: true) == 0
            dec.field({{name.id.stringify}}) do
              {% t = type.resolve %}
              {% inner = t.union? ? t.union_types.reject { |x| x == Nil }.first : t %}
              {% if !t.union? && t == String %}
                if v = dec.string(value)
                  @{{name.id}} = v
                end
              {% elsif !t.union? && t == UInt64 %}
                if v = dec.uint(value)
                  @{{name.id}} = v
                end
              {% elsif !t.union? %}
                if obj = dec.object(value, {{t}}::GO_NAME)
                  target = @{{name.id}}
                  target.decode_object(obj, dec)
                  @{{name.id}} = target
                end
              {% elsif inner == String %}
                if value.nil?
                  @{{name.id}} = nil
                elsif v = dec.string(value)
                  @{{name.id}} = v
                end
              {% elsif inner == Bool %}
                if value.nil?
                  @{{name.id}} = nil
                else
                  v = dec.bool(value)
                  @{{name.id}} = v unless v.nil?
                end
              {% elsif inner == UInt64 %}
                if value.nil?
                  @{{name.id}} = nil
                elsif v = dec.uint(value)
                  @{{name.id}} = v
                end
              {% else %}
                if value.nil?
                  @{{name.id}} = nil
                elsif obj = dec.object(value, {{inner}}::GO_NAME)
                  target = @{{name.id}} || {{inner}}.new
                  target.decode_object(obj, dec)
                  @{{name.id}} = target
                end
              {% end %}
            end
            return true
          end
        {% end %}
        {% if embedded %}
          return @{{embedded.id}}.decode_field(key, value, dec)
        {% end %}
        false
      end

      # :nodoc:
      def decode_object(obj : ::Calamus::Markdown::GoJSON::Object, dec : ::Calamus::Markdown::GoJSON::Decoder) : Nil
        obj.members.each { |(key, value)| decode_field(key, value, dec) }
      end
    end
  end
end
