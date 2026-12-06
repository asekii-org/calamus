module Calamus
  # Raised after all handlers of an event ran when some of them raised.
  #
  # The operation that fired the event has completed.
  class HookError < Exception
    # Returns the exceptions the handlers raised, in the order they ran.
    getter errors : Array(Exception)

    def initialize(@errors : Array(Exception))
      first = errors.first
      message = errors.size == 1 ? "hook handler raised: #{first.message}" : "#{errors.size} hook handlers raised, first: #{first.message}"
      super(message, first)
    end
  end

  # The event handlers of one `Scope`.
  #
  # An event is any value; its type selects the handlers. Running an event
  # in a scope runs the handlers of its parents first, so global handlers
  # run before buffer handlers, and those before view handlers.
  #
  # ```
  # record Saved, buffer : Calamus::Buffer
  #
  # editor.hooks.on(Saved, group: "lint") { |event| lint(event.buffer) }
  # buffer.hooks.run(Saved.new(buffer))
  # editor.hooks.remove("lint")
  # ```
  class Hooks
    private abstract class AnyHandlerList
      abstract def remove(& : String -> Bool) : Nil
    end

    # The handlers of one event type and the events of that type that are
    # running in the scope.
    private class HandlerList(T) < AnyHandlerList
      @handlers = [] of Handler(T)
      @running = [] of T

      def <<(handler : Handler(T)) : Nil
        @handlers << handler
      end

      def running?(event : T) : Bool
        @running.includes?(event)
      end

      def enter(event : T) : Nil
        @running << event
      end

      def leave : Nil
        @running.pop
      end

      def matching(only_always : Bool, disabled : Pattern?) : Array(Handler(T))
        @handlers.select do |handler|
          (!only_always || handler.always?) &&
            (handler.group.empty? || disabled.nil? || !disabled.full_match?(handler.group))
        end
      end

      def delete(handler : Handler(T)) : Nil
        handler.removed = true
        @handlers.reject!(&.same?(handler))
      end

      def remove(& : String -> Bool) : Nil
        @handlers.reject! do |handler|
          (yield handler.group).tap { |removed| handler.removed = true if removed }
        end
      end
    end

    private class Handler(T)
      getter group : String
      getter? once : Bool
      getter? always : Bool
      property? removed : Bool = false

      def initialize(@group : String, @once : Bool, @always : Bool, @block : T -> Nil)
      end

      def call(event : T) : Nil
        @block.call(event)
      end
    end

    @lists = {} of Int32 => AnyHandlerList

    protected def initialize(@scope : Scope)
    end

    # Adds a handler that runs with each *event* run in the scope or in a
    # scope below it.
    #
    # *group* names the handler for `#remove` and `Options::DISABLED_HOOKS`.
    # With *once*, the handler is removed after it ran without raising. With
    # *always*, it also runs inside `Scope#without_hooks`.
    #
    # A handler does not run for an event equal to one it is already
    # handling, so handlers that cause their own event do not recurse.
    def on(event : T.class, *, group : String = "", once : Bool = false, always : Bool = false, &block : T -> _) : Nil forall T
      list = (@lists[T.crystal_type_id] ||= HandlerList(T).new).as(HandlerList(T))
      list << Handler(T).new(group, once, always, ->(value : T) { block.call(value); nil })
    end

    # Removes the handlers of *group*.
    def remove(group : String) : Nil
      @lists.each_value(&.remove { |name| name == group })
    end

    # Removes the handlers whose group fully matches *groups*.
    def remove(groups : Pattern) : Nil
      @lists.each_value(&.remove { |name| groups.full_match?(name) })
    end

    # Runs the handlers of *event* in the scope and its parents.
    #
    # Raises `HookError` after all handlers ran when some of them raised.
    def run(event) : Nil
      @scope.run_hooks(event)
    end

    protected def list?(type : T.class) : HandlerList(T)? forall T
      @lists[T.crystal_type_id]?.try &.as(HandlerList(T))
    end
  end
end
