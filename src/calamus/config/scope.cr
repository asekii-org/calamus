module Calamus
  # Fired in a scope after `Scope#[]=` or `Scope#unset` changed the value
  # *option* has there.
  record OptionChanged, scope : Scope, option : OptionKey

  # A level of option values and hook handlers: an `Editor`, a `Buffer` or
  # a `View`.
  #
  # A view's parent is its buffer and a buffer's parent is its editor. A
  # scope reads an option from the nearest scope up this chain that sets
  # it, falling back to `Option#default`.
  #
  # ```
  # editor[Calamus::Options::TABSTOP] = 4
  # buffer[Calamus::Options::TABSTOP] # => 4
  # buffer[Calamus::Options::TABSTOP] = 2
  # view[Calamus::Options::TABSTOP] # => 2
  # ```
  abstract class Scope
    private abstract class Slot
    end

    private class Cell(T) < Slot
      getter value : T

      def initialize(@value : T)
      end
    end

    # Returns the scope options and handlers are inherited from, or `nil`
    # for the top scope.
    getter parent : Scope? = nil

    protected setter parent : Scope?

    @slots : Array(Slot?)? = nil
    @hooks : Hooks? = nil
    @hooks_disabled = 0

    # Returns the value of *option* in the scope.
    def [](option : Option(T)) : T forall T
      scope = self
      while scope
        if slot = scope.slot?(option.id)
          return slot.as(Cell(T)).value
        end
        scope = scope.parent
      end
      option.default
    end

    # Sets *option* to *value* in the scope and fires `OptionChanged` when
    # the scope's value changed.
    #
    # Raises `HookError` after the change when a handler raised.
    def []=(option : Option(T), value : T) : T forall T
      assign(option, value)
    end

    # Sets the list *option* to *values*, whose elements may be of any
    # subtype of the option's element type, and fires `OptionChanged` when
    # the scope's value changed.
    #
    # ```
    # editor[Calamus::Options::COMPLETERS] = {Calamus::Completers::Lines.new}
    # ```
    def []=(option : Option(Indexable(T)), values : Indexable) : Indexable(T) forall T
      assign(option, Array(T).new(values.size) { |index| values[index].as(T) })
    end

    private def assign(option : Option(T), value : T) : T forall T
      previous = self[option]
      slots = @slots ||= [] of Slot?
      id = option.id
      slots.concat(Array(Slot?).new(id + 1 - slots.size, nil)) if slots.size <= id
      slots[id] = Cell(T).new(value)
      run_hooks(OptionChanged.new(self, option)) unless previous == value
      value
    end

    # Removes *option* from the scope, so it reads the value of its parent,
    # and fires `OptionChanged` when that changed the scope's value.
    #
    # Raises `HookError` after the change when a handler raised.
    def unset(option : Option(T)) : Nil forall T
      return unless local?(option)
      previous = self[option]
      @slots.try { |slots| slots[option.id] = nil }
      run_hooks(OptionChanged.new(self, option)) unless previous == self[option]
    end

    # Returns `true` when the scope itself sets *option*.
    def local?(option : OptionKey) : Bool
      !slot?(option.id).nil?
    end

    # Returns the event handlers of the scope.
    def hooks : Hooks
      @hooks ||= Hooks.new(self)
    end

    # Yields with hooks disabled for events run in the scope and the scopes
    # below it, and returns the block's value.
    #
    # Only handlers added with `always: true` run meanwhile.
    def without_hooks(& : -> U) : U forall U
      @hooks_disabled += 1
      begin
        yield
      ensure
        @hooks_disabled -= 1
      end
    end

    protected def slot?(id : Int32) : Slot?
      @slots.try { |slots| slots[id]? }
    end

    protected def run_hooks(event) : Nil
      errors = collect_hooks(event)
      raise HookError.new(errors) if errors
    end

    # Runs the handlers of *event* and returns the exceptions they raised.
    protected def collect_hooks(event) : Array(Exception)?
      run_hooks(event, hooks_disabled?, self[Options::DISABLED_HOOKS], nil)
    end

    protected def run_hooks(event : T, only_always : Bool, disabled : Pattern?,
                            errors : Array(Exception)?) : Array(Exception)? forall T
      parent = @parent
      list = @hooks.try &.list?(T)
      unless list
        return parent ? parent.run_hooks(event, only_always, disabled, errors) : errors
      end
      return errors if list.running?(event)

      handlers = list.matching(only_always, disabled)
      list.enter(event)
      begin
        errors = parent.run_hooks(event, only_always, disabled, errors) if parent
        handlers.each do |handler|
          next if handler.removed?
          begin
            handler.call(event)
            list.delete(handler) if handler.once?
          rescue ex
            (errors ||= [] of Exception) << ex
          end
        end
      ensure
        list.leave
      end
      errors
    end

    protected def hooks_disabled? : Bool
      scope = self
      while scope
        return true if scope.@hooks_disabled > 0
        scope = scope.parent
      end
      false
    end
  end
end
