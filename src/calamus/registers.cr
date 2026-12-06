module Calamus
  # Raised for a register name that does not exist, or that `Registers`
  # does not store.
  class RegisterError < Exception
  end

  # Kakoune's stored registers: named lists of strings, one per selection.
  #
  # Names are single characters, case-insensitive. Letters, `"`, `^` and
  # `@` hold the last list set. The history registers `/`, `|`, `:` and
  # `\` keep every distinct value set, newest first. `_` discards what is
  # set and reads as `""`. An empty register reads as `[""]`.
  #
  # ```
  # registers = Registers.new
  # registers['"'] = ["one", "two"]
  # registers['"'].to_a    # => ["one", "two"]
  # registers.main('"', 5) # => "two"
  # registers['/'] = ["foo"]
  # registers['/'] = ["bar"]
  # registers['/'].to_a # => ["bar", "foo"]
  # ```
  class Registers
    # How a register keeps its values.
    enum Kind
      # Holds the last list set.
      Static
      # Keeps distinct values, newest first.
      History
      # Discards values and reads as `""`.
      Null
      # Computed from the selections by an editor: `%`, `.`, `#` and the
      # capture registers `0` to `9`. `Registers` does not store them.
      Dynamic
    end

    # The number of values a history register keeps.
    HISTORY_LIMIT = 1000

    # The long names of registers, as Kakoune accepts them.
    NAMES = {
      "slash"      => '/',
      "dquote"     => '"',
      "pipe"       => '|',
      "caret"      => '^',
      "arobase"    => '@',
      "percent"    => '%',
      "dot"        => '.',
      "hash"       => '#',
      "underscore" => '_',
      "colon"      => ':',
    }

    private EMPTY = [""]

    # Returns the kind of register *name*, or `nil` when there is none.
    def self.kind(name : Char) : Kind?
      case name.downcase
      when 'a'..'z', '"', '^', '@' then Kind::Static
      when '/', '|', ':', '\\'     then Kind::History
      when '_'                     then Kind::Null
      when '%', '.', '#', '0'..'9' then Kind::Dynamic
      end
    end

    # Returns the register named *name*: a single character or a long name
    # from `NAMES`.
    #
    # Raises `RegisterError` when no register has that name.
    def self.resolve(name : String) : Char
      char = name.size == 1 ? name[0] : NAMES[name]?
      raise RegisterError.new("no such register: '#{name}'") unless char && kind(char)
      char.downcase
    end

    @contents = {} of Char => Array(String)
    @scope : Scope? = nil

    # Returns empty registers.
    def initialize
    end

    # Returns empty registers that fire `RegisterModified` in *scope*.
    protected def initialize(@scope : Scope)
    end

    # Returns the values of register *name*.
    #
    # The view is read-only and must not be kept across a change to the
    # register. Raises `RegisterError` for an unknown or dynamic register.
    def [](name : Char) : ArrayView(String)
      name = stored(name)
      values = @contents[name]?
      ArrayView.new(values.nil? || values.empty? ? EMPTY : values)
    end

    # Returns the value of register *name* for the selection *main_index*:
    # the value at that index, or the last one when there are fewer. A
    # history register returns its newest value.
    #
    # Raises `RegisterError` for an unknown or dynamic register.
    def main(name : Char, main_index : Int) : String
      return @contents[name.downcase]?.try(&.first?) || "" if Registers.kind(name) == Kind::History
      values = self[name]
      values[Math.min(main_index, values.size - 1)]
    end

    # Sets register *name* to *values*. A history register moves each
    # value to its front instead, keeping `HISTORY_LIMIT` values.
    #
    # The registers of an `Editor` then fire `RegisterModified` in it.
    # Raises `RegisterError` for an unknown or dynamic register, and
    # `HookError` after the change when a handler raised.
    def []=(name : Char, values : Indexable(String)) : Indexable(String)
      store(name, values)
      @scope.try &.run_hooks(RegisterModified.new(nil, name.downcase))
      values
    end

    # Sets register *name* to *values* without firing `RegisterModified`.
    protected def store(name : Char, values : Indexable(String)) : Nil
      name = stored(name)
      case Registers.kind(name)
      when Kind::Static
        @contents[name] = values.to_a
      when Kind::History
        history = @contents[name] ||= [] of String
        values.reverse_each do |value|
          history.delete(value)
          history.unshift(value)
        end
        history.pop(history.size - HISTORY_LIMIT) if history.size > HISTORY_LIMIT
      end
    end

    # Returns a copy of the values of register *name*, for `#restore`.
    #
    # Raises `RegisterError` for an unknown or dynamic register.
    def save(name : Char) : Array(String)
      self[name].to_a
    end

    # Sets register *name* back to *values* saved by `#save`. A history
    # register takes them as they are, without empty strings.
    #
    # Raises `RegisterError` for an unknown or dynamic register.
    def restore(name : Char, values : Indexable(String)) : Nil
      name = stored(name)
      case Registers.kind(name)
      when Kind::Static
        @contents[name] = values.to_a
      when Kind::History
        @contents[name] = values.reject(&.empty?)
      end
    end

    private def stored(name : Char) : Char
      case Registers.kind(name)
      when nil
        raise RegisterError.new("no such register: '#{name}'")
      when Kind::Dynamic
        raise RegisterError.new("register '#{name}' is computed from the selections")
      end
      name.downcase
    end
  end
end
