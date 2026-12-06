module Calamus
  # :nodoc:
  module RegexEngine
    @[Flags]
    enum Mode
      Backward
      Search
      AnyMatch
      NoSaves
    end

    @[Flags]
    enum ExecFlags
      NotBeginOfLine
      NotEndOfLine
      NotBeginOfWord
      NotEndOfWord
      NotInitialNull
    end

    # Runs a `Program` over the bytes between two iterators of type *I*, one
    # thread per live instruction, so matching takes linear time.
    class VM(I)
      private END_CODEPOINT = -1.unsafe_chr

      private record Thread, inst : Int32, saves : Int32
      private record Config(J), start : J, stop : J, subject_begin : J, subject_end : J, flags : ExecFlags

      @first_inst : Int32
      @last_inst : Int32
      @last_step : Slice(UInt16)
      @current = [] of Thread
      @next = [] of Thread
      @save_count : Int32
      @positions = [] of I
      @valid = [] of Bool
      @refcounts = [] of Int32
      @next_free = [] of Int32
      @first_free = -1
      @captures = -1
      @found = false

      def initialize(@program : Program, @mode : Mode = Mode::None)
        if forward?
          raise ArgumentError.new("pattern was not compiled for forward matching") unless @program.forward?
          @first_inst = 0
          @last_inst = @program.backward? ? @program.first_backward_inst : @program.instructions.size
        else
          raise ArgumentError.new("pattern was not compiled for backward matching") unless @program.backward?
          @first_inst = @program.first_backward_inst
          @last_inst = @program.instructions.size
        end
        @last_step = Slice(UInt16).new(@program.instructions.size, 0_u16)
        @save_count = @program.save_count
      end

      def forward? : Bool
        !@mode.backward?
      end

      # Returns whether the program matches between *start* and *stop*, which
      # lie in the subject from *subject_begin* to *subject_end*.
      def exec(start : I, stop : I, subject_begin : I, subject_end : I, flags : ExecFlags = ExecFlags::None) : Bool
        return false if flags.not_initial_null? && start == stop
        config = if forward?
                   Config.new(start, stop, subject_begin, subject_end, flags)
                 else
                   Config.new(stop, start, subject_begin, subject_end, flags)
                 end
        exec_program(forward? ? start : stop, config)
        @next.each { |thread| release_saves(thread.saves) }
        @next.clear
        @found
      end

      # Returns the positions saved by the last match, `nil` for the groups
      # that did not take part, or an empty array without saves.
      def captures : Array(I?)
        return [] of I? if @captures < 0
        base = @captures * @save_count
        Array(I?).new(@save_count) { |slot| @valid[base + slot] ? @positions[base + slot] : nil }
      end

      # Returns the last match, which must exist and have saves.
      def match : Match(I)
        saves = captures
        Match.new(saves[0].not_nil!, saves[1].not_nil!, saves)
      end

      private def exec_program(start : I, config : Config(I)) : Nil
        release_saves(@captures)
        @captures = -1
        @found = false

        desc = forward? ? @program.forward_start_desc : @program.backward_start_desc
        next_start = start
        if desc
          next_start = find_next_start(start, config.stop, desc) if @mode.search?
          # A start description means the match consumes at least one character.
          return if next_start == config.stop
          return if !@mode.search? && !desc.map[forward? ? start.value : start.pred.value]
        end

        @current << Thread.new(@first_inst, -1)
        current_step = UInt16::MAX
        pos = next_start
        while pos != config.stop
          current_step = advance_step(current_step)
          cp, next_pos = read_codepoint(pos, config)

          until @current.empty?
            step_current_thread(pos, cp, current_step, config)
          end

          if @mode.search? && !@found
            if desc
              next_start = find_next_start(next_pos, config.stop, desc) if pos == next_start
              next_pos = next_start if @next.empty?
            end
            @next << Thread.new(@first_inst, -1) if desc.nil? || next_pos == next_start
          elsif @next.empty? || (@found && @mode.any_match?)
            return
          end

          pos = next_pos
          swap_next
        end

        current_step = advance_step(current_step)
        until @current.empty?
          step_current_thread(pos, END_CODEPOINT, current_step, config)
        end
      end

      # Returns the step after *step*, resetting the step marks when it wraps
      # since step 0 is never valid.
      @[AlwaysInline]
      private def advance_step(step : UInt16) : UInt16
        step &+= 1
        return step unless step == 0
        (@first_inst...@last_inst).each { |index| @last_step[index] = 0_u16 }
        1_u16
      end

      # Steps the top thread until it consumes the character *cp* at *pos*,
      # matches or fails.
      private def step_current_thread(pos : I, cp : Char, current_step : UInt16, config : Config(I)) : Nil
        thread = @current.pop
        instructions = @program.instructions
        loop do
          index = thread.inst
          inst = instructions.unsafe_fetch(index)
          thread = thread.copy_with(inst: index + 1)
          return release_saves(thread.saves) if @last_step[index] == current_step
          @last_step[index] = current_step

          case inst.op
          in .match?
            if (pos != config.stop && !@mode.search?) || (config.flags.not_initial_null? && pos == config.start)
              return release_saves(thread.saves)
            end
            release_saves(@captures)
            @captures = thread.saves
            @found = true
            @current.each { |other| release_saves(other.saves) }
            @current.clear
            return
          in .literal?
            actual = inst.ignore_case? ? Unicode.to_lower(cp) : cp
            return consumed(thread, pos != config.stop && inst.param == actual.ord)
          in .any_char?
            return consumed(thread, true)
          in .any_char_except_new_line?
            return consumed(thread, pos != config.stop && cp != '\n')
          in .char_range?
            actual = (inst.ignore_case? ? Unicode.to_lower(cp) : cp).ord
            return consumed(thread, pos != config.stop && (inst.range_min <= actual <= inst.range_max) != inst.flag?)
          in .char_type?
            return consumed(thread, pos != config.stop && RegexEngine.ctype?(CharacterType.new(inst.param.to_u8), cp))
          in .char_class?
            return consumed(thread, pos != config.stop && @program.character_classes[inst.param].matches?(cp))
          in .jump?
            thread = thread.copy_with(inst: index + inst.param)
          in .split?
            target = index + inst.param
            if @last_step[target] != current_step
              @refcounts[thread.saves] += 1 if thread.saves >= 0
              if inst.flag?
                @current << Thread.new(target, thread.saves)
              else
                @current << thread
                thread = thread.copy_with(inst: target)
              end
            end
          in .save?
            next if @mode.no_saves?
            if thread.saves < 0
              thread = thread.copy_with(saves: new_saves(-1, pos))
            elsif @refcounts[thread.saves] > 1
              @refcounts[thread.saves] -= 1
              thread = thread.copy_with(saves: new_saves(thread.saves, pos))
            end
            slot = thread.saves * @save_count + inst.param
            @positions[slot] = pos
            @valid[slot] = true
          in .line_assertion?
            holds = inst.flag? ? line_start?(pos, config) : line_end?(pos, config)
            return release_saves(thread.saves) unless holds
          in .subject_assertion?
            return release_saves(thread.saves) if pos != (inst.flag? ? config.subject_begin : config.subject_end)
          in .word_boundary?
            return release_saves(thread.saves) if word_boundary?(pos, config) != inst.flag?
          in .look_around?
            return release_saves(thread.saves) if lookaround(inst, pos, config) != inst.positive?
          end
        end
      end

      @[AlwaysInline]
      private def consumed(thread : Thread, success : Bool) : Nil
        if success
          @next << thread
        else
          release_saves(thread.saves)
        end
      end

      # Makes the threads pushed for the next character current, the first
      # pushed on top.
      @[AlwaysInline]
      private def swap_next : Nil
        @current, @next = @next, @current
        @current.reverse!
      end

      # Returns a fresh save slot, a copy of slot *source* or empty when it is
      # negative. *pos* fills new positions until they are saved.
      private def new_saves(source : Int32, pos : I) : Int32
        count = @save_count
        if @first_free >= 0
          index = @first_free
          @first_free = @next_free[index]
          @refcounts[index] = 1
          base = index * count
          if source >= 0
            from = source * count
            count.times do |slot|
              @positions[base + slot] = @positions[from + slot]
              @valid[base + slot] = @valid[from + slot]
            end
          else
            count.times { |slot| @valid[base + slot] = false }
          end
          return index
        end

        index = @refcounts.size
        @refcounts << 1
        @next_free << -1
        if source >= 0
          from = source * count
          count.times do |slot|
            @positions << @positions[from + slot]
            @valid << @valid[from + slot]
          end
        else
          count.times do
            @positions << pos
            @valid << false
          end
        end
        index
      end

      private def release_saves(index : Int32) : Nil
        return if index < 0
        if @refcounts[index] == 1
          @next_free[index] = @first_free
          @first_free = index
        else
          @refcounts[index] -= 1
        end
      end

      # Reads the next codepoint in the direction of the program; returns it
      # and the position past it.
      @[AlwaysInline]
      private def read_codepoint(pos : I, config : Config(I)) : {Char, I}
        if forward?
          Utf8.read(pos, config.stop)
        else
          previous = Utf8.previous(pos, config.stop)
          {Utf8.codepoint(previous, config.start), previous}
        end
      end

      # Returns the next position a match may start from, or *stop*.
      private def find_next_start(start : I, stop : I, desc : StartDesc) : I
        pos = start
        map = desc.map
        offset = desc.offset
        if (start_byte = desc.start_byte) != 0
          while pos != stop
            if forward?
              return Utf8.advance(pos, start, CharCount.new(-offset)) if pos.value == start_byte
              pos = pos.succ
            else
              previous = Utf8.previous(pos, stop)
              return Utf8.advance(pos, start, CharCount.new(offset)) if previous.value == start_byte
              pos = previous
            end
          end
        end

        while pos != stop
          if forward?
            return Utf8.advance(pos, start, CharCount.new(-offset)) if map[pos.value]
            pos = pos.succ
          else
            previous = Utf8.previous(pos, stop)
            return Utf8.advance(pos, start, CharCount.new(offset)) if map[previous.value]
            pos = previous
          end
        end
        pos
      end

      private def lookaround(inst : Instruction, pos : I, config : Config(I)) : Bool
        ahead = inst.flag?
        index = inst.param
        lookarounds = @program.lookarounds

        unless ahead
          return lookarounds[index] == Program::LOOKAROUND_END if pos == config.subject_begin
          pos = Utf8.previous(pos, config.subject_begin)
        end

        while (op = lookarounds[index]) != Program::LOOKAROUND_END
          return false if ahead && pos == config.subject_end

          cp = Utf8.codepoint(pos, config.subject_end)
          cp = Unicode.to_lower(cp) if inst.ignore_case?

          if op == Program::LOOKAROUND_ANY_CHAR
            # any character matches
          elsif op == Program::LOOKAROUND_ANY_EXCEPT_EOL
            return false if cp == '\n'
          elsif Program::LOOKAROUND_CHAR_CLASS <= op < Program::LOOKAROUND_CHAR_TYPE
            return false unless @program.character_classes[op - Program::LOOKAROUND_CHAR_CLASS].matches?(cp)
          elsif Program::LOOKAROUND_CHAR_TYPE <= op < Program::LOOKAROUND_OP_END
            return false unless RegexEngine.ctype?(CharacterType.new((op & 0xFF).to_u8), cp)
          elsif op != cp.ord
            return false
          end

          index += 1
          return lookarounds[index] == Program::LOOKAROUND_END if !ahead && pos == config.subject_begin
          pos = ahead ? Utf8.next(pos, config.subject_end) : Utf8.previous(pos, config.subject_begin)
        end
        true
      end

      private def line_start?(pos : I, config : Config(I)) : Bool
        return !config.flags.not_begin_of_line? if pos == config.subject_begin
        pos.pred.value == '\n'.ord
      end

      private def line_end?(pos : I, config : Config(I)) : Bool
        return !config.flags.not_end_of_line? if pos == config.subject_end
        pos.value == '\n'.ord
      end

      private def word_boundary?(pos : I, config : Config(I)) : Bool
        return !config.flags.not_begin_of_word? if pos == config.subject_begin
        return !config.flags.not_end_of_word? if pos == config.subject_end
        before = Utf8.codepoint(Utf8.previous(pos, config.subject_begin), config.subject_end)
        Unicode.word?(before) != Unicode.word?(Utf8.codepoint(pos, config.subject_end))
      end
    end

    # A match from *first* to *last*, with the positions of every group in
    # *saves*, two per group, `nil` for the groups that did not take part.
    record Match(I), first : I, last : I, saves : Array(I?) do
      def empty? : Bool
        first == last
      end
    end

    # Iterates the matches a search-mode `VM` with saves finds from
    # *begin_pos* to *end_pos*, in the VM's direction, like Kakoune's
    # `RegexIterator`: after an empty match, the next one must not be empty
    # at the same place.
    class MatchIterator(I)
      include Iterator(Match(I))

      @next_pos : I
      @after_empty = false

      def initialize(@vm : VM(I), @begin_pos : I, @end_pos : I, @subject_begin : I, @subject_end : I,
                     @flags : ExecFlags = ExecFlags::None)
        @next_pos = @vm.forward? ? @begin_pos : @end_pos
      end

      def next
        next_match || stop
      end

      # Returns the next match, or `nil` after the last one.
      def next_match : Match(I)?
        flags = @after_empty ? @flags | ExecFlags::NotInitialNull : @flags
        found = if @vm.forward?
                  @vm.exec(@next_pos, @end_pos, @subject_begin, @subject_end, flags)
                else
                  @vm.exec(@begin_pos, @next_pos, @subject_begin, @subject_end, flags)
                end
        return unless found
        match = @vm.match
        @after_empty = match.empty?
        @next_pos = @vm.forward? ? match.last : match.first
        match
      end
    end
  end
end
