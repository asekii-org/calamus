module Calamus::Pager
  # A command the pager's `:` prompt runs. `CommandTable#run` raises it for an unknown command or a bad argument.
  class CommandError < Exception
  end

  # A named command: the arguments it takes as help shows them, what it does, the words its first argument
  # completes to, other names, and what it runs with the words after its name. With *raw* it gets everything after
  # the name as one argument, spaces included.
  record CommandSpec, name : String, args : String, help : String, run : Proc(Array(String), TUI::Cmd?),
    choices : Array(String) = [] of String, aliases : Array(String) = [] of String,
    raw : Bool = false do
    # Returns the name with the arguments, as help lists it.
    def usage : String
      args.empty? ? name : "#{name} #{args}"
    end
  end

  # The commands a prompt runs, completes and lists, in the order they were added.
  #
  # ```
  # table = Calamus::Pager::CommandTable.new
  # table << Calamus::Pager::CommandSpec.new("clear", "", "drop the blocks", ->(_args : Array(String)) { nil })
  # table.run("clear")
  # ```
  class CommandTable
    getter specs = [] of CommandSpec
    # What runs a line whose first word names no command, such as a line number; nil reports it as unknown.
    property fallback : Proc(String, Array(String), TUI::Cmd?)? = nil

    # Adds *spec*, in place of a command of the same name.
    def <<(spec : CommandSpec) : self
      if index = @specs.index { |s| s.name == spec.name }
        @specs[index] = spec
      else
        @specs << spec
      end
      self
    end

    # Removes the command named *name*.
    def delete(name : String) : Nil
      @specs.reject! { |s| s.name == name }
    end

    # Returns the command *name* names, by its name or another.
    def [](name : String) : CommandSpec?
      @specs.find { |s| s.name == name } || @specs.find(&.aliases.includes?(name))
    end

    # Runs *line*: its first word names the command, the rest are its arguments.
    #
    # Raises `CommandError` when no command has that name and the fallback does not take it, or when the command
    # rejects its arguments.
    def run(line : String) : TUI::Cmd?
      words = line.split
      name = words.shift? || return nil
      if spec = self[name]
        words = [line.strip.lchop(name).lstrip] if spec.raw && !words.empty?
        return spec.run.call(words)
      end
      fallback = @fallback || raise CommandError.new("unknown command: #{name}")
      fallback.call(name, words)
    end

    # Returns *text* with its last word completed as far as the commands, or the choices of the command it names,
    # agree; a word only one of them starts gets a space after it.
    def complete(text : String) : String
      words = text.split
      words << "" if text.empty? || text.ends_with?(' ')
      return text if words.size > 2
      word = words.last
      candidates = if words.size == 1
                     @specs.map(&.name)
                   else
                     self[words.first].try(&.choices) || [] of String
                   end
      found = candidates.select(&.starts_with?(word))
      return text if found.empty?
      done = found.size == 1 ? found.first + " " : common_prefix(found)
      return text if done.size <= word.size
      text[0, text.size - word.size] + done
    end

    # Returns what to show while *text* is typed: the usage and help of the command it names, the choices its
    # first argument still has, or the names of the commands it can still become.
    def hint(text : String) : String
      words = text.split
      first = words.first? || ""
      if text.ends_with?(' ') || words.size > 1
        spec = self[first] || return "unknown command: #{first}"
        rest = words.size > 1 && !text.ends_with?(' ') ? words.last : ""
        choices = spec.choices.select(&.starts_with?(rest))
        return choices.join(" ") if words.size <= 2 && !choices.empty? && !rest.empty?
        return "#{spec.usage} — #{spec.help}"
      end
      found = @specs.select(&.name.starts_with?(first))
      return "#{found.first.usage} — #{found.first.help}" if found.size == 1
      found.empty? ? "no command starts with #{first}" : found.join(" ", &.name)
    end

    # Returns each command's usage and help, for a help pane.
    def help_rows : Array({String, String})
      @specs.map { |s| {s.usage, s.help} }
    end

    private def common_prefix(words : Array(String)) : String
      first = words.first
      size = first.size
      words.each do |w|
        size = Math.min(size, w.size)
        size.times do |i|
          if w[i] != first[i]
            size = i
            break
          end
        end
      end
      first[0, size]
    end
  end
end
