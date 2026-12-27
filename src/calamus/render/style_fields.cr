require "yaml"

module Calamus::Markdown
  # Reads structs from YAML, and so from JSON. Keys match fields without regard to case; unknown keys are ignored;
  # null clears a nilable field and leaves any other as it is.
  #
  # `YAML::Serializable` cannot do this: a struct's own fields and those of its embedded struct share one mapping.
  # :nodoc:
  module StyleFields
    # A theme file being read; *name* is the name its errors quote. :nodoc:
    struct Source
      def initialize(@name : String)
      end

      # Yields the root node of *yaml* unless it is empty or null.
      def root(yaml : String, & : YAML::Nodes::Node ->) : Nil
        node = YAML::Nodes.parse(yaml).nodes.first?
        yield node if node && !null?(node)
      rescue ex : YAML::ParseException
        raise Calamus::Error.new("#{@name}: #{ex.message}")
      end

      # Yields the key, value and dotted path of each entry of the mapping *node* found at *path*.
      def each_field(node : YAML::Nodes::Node, path : String, & : String, YAML::Nodes::Node, String ->) : Nil
        mapping = resolve(node)
        mismatch(node, path, "a mapping") unless mapping.is_a?(YAML::Nodes::Mapping)
        mapping.each do |key, value|
          key = resolve(key)
          next unless key.is_a?(YAML::Nodes::Scalar)
          yield key.value, value, path.empty? ? key.value : "#{path}.#{key.value}"
        end
      end

      def null?(node : YAML::Nodes::Node) : Bool
        node = resolve(node)
        node.is_a?(YAML::Nodes::Scalar) && YAML::Schema::Core.parse_scalar(node).nil?
      end

      # The readers return nil for null.
      def read(type : String.class, node : YAML::Nodes::Node, path : String) : String?
        return if null?(node)
        scalar = resolve(node)
        scalar.is_a?(YAML::Nodes::Scalar) ? scalar.value : mismatch(node, path, "text")
      end

      def read(type : Bool.class, node : YAML::Nodes::Node, path : String) : Bool?
        return if null?(node)
        scalar = resolve(node)
        value = YAML::Schema::Core.parse_scalar(scalar) if scalar.is_a?(YAML::Nodes::Scalar)
        value.is_a?(Bool) ? value : mismatch(node, path, "true or false")
      end

      def read(type : UInt64.class, node : YAML::Nodes::Node, path : String) : UInt64?
        return if null?(node)
        scalar = resolve(node)
        value = YAML::Schema::Core.parse_scalar(scalar) if scalar.is_a?(YAML::Nodes::Scalar)
        value.is_a?(Int64) && value >= 0 ? value.to_u64 : mismatch(node, path, "a whole number")
      end

      private def resolve(node : YAML::Nodes::Node) : YAML::Nodes::Node
        node.is_a?(YAML::Nodes::Alias) ? (node.value || node) : node
      end

      private def mismatch(node : YAML::Nodes::Node, path : String, expected : String) : NoReturn
        path = "theme" if path.empty?
        raise Calamus::Error.new("#{@name}:#{node.start_line}: #{path}: expected #{expected}")
      end
    end

    # Declares a property per field and the methods reading them. Keys that name no field go to the property
    # *embedded*.
    macro define(embedded = nil, **fields)
      {% for name, type in fields %}
        {% t = type.resolve %}
        property {{name.id}} : {{type}} = {% if t.union? %}nil{% elsif t == String %}""{% elsif t == UInt64 %}0_u64{% else %}{{type}}.new{% end %}
      {% end %}

      # :nodoc:
      def read_fields(node : YAML::Nodes::Node, source : StyleFields::Source, path : String = "") : Nil
        source.each_field(node, path) { |key, value, at| read_field(key, value, source, at) }
      end

      # :nodoc:
      def read_field(key : String, node : YAML::Nodes::Node, source : StyleFields::Source, path : String) : Nil
        {% for name, type in fields %}
          {% t = type.resolve %}
          {% inner = t.union? ? t.union_types.reject { |x| x == Nil }.first : t %}
          if key.compare({{name.stringify}}, case_insensitive: true) == 0
            {% if [String, Bool, UInt64].any? { |x| x.resolve == inner } %}
              {% if t.union? %}
                @{{name.id}} = source.read({{inner}}, node, path)
              {% else %}
                source.read({{inner}}, node, path).try { |value| @{{name.id}} = value }
              {% end %}
            {% else %}
              if source.null?(node)
                {% if t.union? %}@{{name.id}} = nil{% end %}
              else
                target = @{{name.id}}{% if t.union? %} || {{inner}}.new{% end %}
                target.read_fields(node, source, path)
                @{{name.id}} = target
              end
            {% end %}
            return
          end
        {% end %}
        {% if embedded %}
          @{{embedded.id}}.read_field(key, node, source, path)
        {% end %}
      end
    end
  end
end
