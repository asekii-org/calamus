module Calamus
  # :nodoc:
  module RegexEngine
    @[Flags]
    enum CompileFlags
      NoSubs
      Optimize
      Backward
      NoForward
    end

    enum Op : UInt8
      Match
      Literal
      AnyChar
      AnyCharExceptNewLine
      CharRange
      CharType
      CharClass
      Jump
      Split
      Save
      LineAssertion
      SubjectAssertion
      WordBoundary
      LookAround
    end

    # Packed into eight bytes like Kakoune's. *param* is the codepoint of a
    # literal, the bits of a character type, the index of a character class
    # or lookaround, the offset of a jump or split, the index of a save, or
    # the bounds of a range (min in bits 0-7, max in bits 8-15). The flag is
    # the negation of a range, the parent priority of a split, the line start
    # or subject begin of an assertion, the positivity of a word boundary or
    # the direction of a lookaround.
    struct Instruction
      private FLAG        = 1_u8
      private IGNORE_CASE = 2_u8
      private POSITIVE    = 4_u8

      @op : Op
      @bits : UInt8
      @param : Int32

      getter op : Op
      getter param : Int32

      def initialize(@op : Op, @param : Int32 = 0, *, flag : Bool = false, ignore_case : Bool = false,
                     positive : Bool = false)
        @bits = (flag ? FLAG : 0_u8) | (ignore_case ? IGNORE_CASE : 0_u8) | (positive ? POSITIVE : 0_u8)
      end

      def flag? : Bool
        @bits & FLAG != 0
      end

      def ignore_case? : Bool
        @bits & IGNORE_CASE != 0
      end

      def positive? : Bool
        @bits & POSITIVE != 0
      end

      def range_min : Int32
        @param & 0xFF
      end

      def range_max : Int32
        (@param >> 8) & 0xFF
      end

      def patched(param : Int32, flag : Bool = flag?) : Instruction
        Instruction.new(@op, param, flag: flag, ignore_case: ignore_case?, positive: positive?)
      end
    end

    # Bytes that can start a match, and how many codepoints before them the
    # match may start.
    class StartDesc
      getter map = Slice(Bool).new(256, false)
      property offset = 0
      property start_byte : UInt8 = 0
    end

    class Program
      LOOKAROUND_OP_BEGIN       = 0xF0000
      LOOKAROUND_ANY_CHAR       = 0xF0000
      LOOKAROUND_ANY_EXCEPT_EOL = 0xF0001
      LOOKAROUND_CHAR_CLASS     = 0xF0002
      LOOKAROUND_CHAR_TYPE      = 0xF8000
      LOOKAROUND_OP_END         = 0xFFFFF
      LOOKAROUND_END            =      -1

      getter instructions = [] of Instruction
      property character_classes = [] of CharacterClass
      getter lookarounds = [] of Int32
      property named_captures = [] of NamedCapture
      property first_backward_inst = -1
      property save_count = 0
      property forward_start_desc : StartDesc? = nil
      property backward_start_desc : StartDesc? = nil

      def forward? : Bool
        @first_backward_inst != 0
      end

      def backward? : Bool
        @first_backward_inst != -1
      end
    end

    def self.compile(source : String, flags : CompileFlags = CompileFlags::None) : Program
      Compiler.new(Parser.parse(source), flags).program
    end

    class Compiler
      private MAX_INSTRUCTIONS  = Int16::MAX.to_i32
      private SINGLE_BYTE_LIMIT = 128

      getter program = Program.new

      def initialize(@parsed : ParsedRegex, @flags : CompileFlags)
        unless @flags.no_forward?
          @program.forward_start_desc = start_desc(true)
          compile_node(0, true)
          optimize(0, @program.instructions.size)
          push_inst(Op::Match)
        end

        if @flags.backward?
          @program.first_backward_inst = @program.instructions.size
          @program.backward_start_desc = start_desc(false)
          compile_node(0, false)
          optimize(@program.first_backward_inst, @program.instructions.size)
          push_inst(Op::Match)
        else
          @program.first_backward_inst = -1
        end

        @program.character_classes = @parsed.character_classes
        @program.named_captures = @parsed.named_captures
        @program.save_count = @parsed.capture_count * 2
      end

      private def compile_node_inner(index : Int32, forward : Bool) : Int32
        node = @parsed.nodes[index]
        start_pos = @program.instructions.size
        ignore_case = node.ignore_case

        save = node.op.in?(NodeOp::Alternation, NodeOp::Sequence) &&
               (node.value == 0 || (node.value != -1 && !@flags.no_subs?))
        push_inst(Op::Save, node.value * 2 + (forward ? 0 : 1)) if save

        goto_inner_end = [] of Int32
        case node.op
        in .literal?
          push_inst(Op::Literal, ignore_case ? RegexEngine.to_lower(node.value) : node.value,
            ignore_case: ignore_case)
        in .any_char?
          push_inst(Op::AnyChar)
        in .any_char_except_new_line?
          push_inst(Op::AnyCharExceptNewLine)
        in .char_class?
          klass = @parsed.character_classes[node.value]
          if klass.ranges.size == 1 && klass.ctypes.none? && klass.ranges[0].max <= UInt8::MAX
            range = klass.ranges[0]
            push_inst(Op::CharRange, range.min | (range.max << 8), flag: klass.negative,
              ignore_case: klass.ignore_case)
          else
            push_inst(Op::CharClass, node.value)
          end
        in .char_type?
          push_inst(Op::CharType, node.value)
        in .sequence?
          @parsed.children(index, forward).each { |child| compile_node(child, forward) }
        in .alternation?
          children = @parsed.children(index)
          children.each { |child| push_inst(Op::Split) if child != index + 1 }
          split_pos = @program.instructions.size
          children.each do |child|
            child_pos = compile_node(child, forward)
            if child != index + 1
              split_pos -= 1
              patch(split_pos, child_pos - split_pos, flag: true)
            end
            goto_inner_end << push_inst(Op::Jump) if @parsed.nodes[child].children_end != node.children_end
          end
        in .look_ahead?, .negative_look_ahead?
          push_inst(Op::LookAround, push_lookaround(index, ignore_case, true), flag: true,
            positive: node.op.look_ahead?, ignore_case: ignore_case)
        in .look_behind?, .negative_look_behind?
          push_inst(Op::LookAround, push_lookaround(index, ignore_case, false), flag: false,
            positive: node.op.look_behind?, ignore_case: ignore_case)
        in .line_start?
          push_inst(Op::LineAssertion, flag: true)
        in .line_end?
          push_inst(Op::LineAssertion, flag: false)
        in .word_boundary?
          push_inst(Op::WordBoundary, flag: true)
        in .not_word_boundary?
          push_inst(Op::WordBoundary, flag: false)
        in .subject_begin?
          push_inst(Op::SubjectAssertion, flag: true)
        in .subject_end?
          push_inst(Op::SubjectAssertion, flag: false)
        in .reset_start?
          push_inst(Op::Save, 0)
        end

        goto_inner_end.each { |jump| patch(jump, @program.instructions.size - jump) }
        push_inst(Op::Save, node.value * 2 + (forward ? 1 : 0)) if save
        start_pos
      end

      private def compile_node(index : Int32, forward : Bool) : Int32
        quantifier = @parsed.nodes[index].quantifier
        start_pos = @program.instructions.size
        goto_ends = [] of Int32

        goto_ends << push_inst(Op::Split, flag: quantifier.greedy) if quantifier.allows_none?

        inner_pos = compile_node_inner(index, forward)
        (1...quantifier.min).each { inner_pos = compile_node_inner(index, forward) }

        if quantifier.allows_infinite_repeat?
          push_inst(Op::Split, inner_pos - @program.instructions.size, flag: !quantifier.greedy)
        else
          (Math.max(1, quantifier.min)...quantifier.max).each do
            goto_ends << push_inst(Op::Split, flag: quantifier.greedy)
            compile_node_inner(index, forward)
          end
        end

        goto_ends.each { |split| patch(split, @program.instructions.size - split) }
        start_pos
      end

      private def push_inst(op : Op, param : Int32 = 0, *, flag : Bool = false, ignore_case : Bool = false,
                            positive : Bool = false) : Int32
        index = @program.instructions.size
        if index >= MAX_INSTRUCTIONS
          raise PatternError.new("regex compiled to more than #{MAX_INSTRUCTIONS} instructions")
        end
        @program.instructions << Instruction.new(op, param, flag: flag, ignore_case: ignore_case, positive: positive)
        index
      end

      private def patch(index : Int32, offset : Int32) : Nil
        @program.instructions[index] = @program.instructions[index].patched(offset)
      end

      private def patch(index : Int32, offset : Int32, *, flag : Bool) : Nil
        @program.instructions[index] = @program.instructions[index].patched(offset, flag)
      end

      private def push_lookaround(index : Int32, ignore_case : Bool, forward : Bool) : Int32
        start = @program.lookarounds.size
        @parsed.children(index, forward).each do |child|
          node = @parsed.nodes[child]
          @program.lookarounds << case node.op
          when .literal?                  then ignore_case ? RegexEngine.to_lower(node.value) : node.value
          when .any_char?                 then Program::LOOKAROUND_ANY_CHAR
          when .any_char_except_new_line? then Program::LOOKAROUND_ANY_EXCEPT_EOL
          when .char_class?               then Program::LOOKAROUND_CHAR_CLASS + node.value
          else                                 Program::LOOKAROUND_CHAR_TYPE | node.value
          end
        end
        @program.lookarounds << Program::LOOKAROUND_END
        start
      end

      private def start_desc(forward : Bool) : StartDesc?
        desc = StartDesc.new
        return nil if compute_start_desc(0, desc, forward) || !desc.map.includes?(false)
        if desc.map.count(true) == 1
          desc.map.each_with_index { |set, byte| desc.start_byte = byte.to_u8 if set }
        end
        desc
      end

      # Marks in *desc* the bytes that can start a match of the node at
      # *index*; returns whether the following nodes still matter.
      private def compute_start_desc(index : Int32, desc : StartDesc, forward : Bool) : Bool
        node = @parsed.nodes[index]
        map = desc.map
        case node.op
        in .literal?
          if node.value < SINGLE_BYTE_LIMIT
            if node.ignore_case
              map[RegexEngine.to_lower(node.value)] = true
              map[RegexEngine.to_upper(node.value)] = true
            else
              map[node.value] = true
            end
          else
            add_multi_byte(map)
          end
          node.quantifier.allows_none?
        in .any_char?
          return true if skip_offset(desc, node.quantifier)
          map.fill(true)
          node.quantifier.allows_none?
        in .any_char_except_new_line?
          return true if skip_offset(desc, node.quantifier)
          SINGLE_BYTE_LIMIT.times { |cp| map[cp] = true unless cp == '\n'.ord }
          # Kakoune leaves out multi-byte starts here, so long `.{n}` runs
          # missed non-ASCII text.
          add_multi_byte(map)
          node.quantifier.allows_none?
        in .char_class?
          klass = @parsed.character_classes[node.value]
          if klass.ctypes.none? && !klass.negative && !klass.ignore_case
            klass.ranges.each do |range|
              (Math.min(range.min, SINGLE_BYTE_LIMIT)...Math.min(range.max + 1, SINGLE_BYTE_LIMIT)).each do |cp|
                map[cp] = true
              end
            end
          else
            SINGLE_BYTE_LIMIT.times { |cp| map[cp] = true if klass.matches?(cp.chr) }
          end
          add_multi_byte(map)
          node.quantifier.allows_none?
        in .char_type?
          ctype = CharacterType.new(node.value.to_u8)
          SINGLE_BYTE_LIMIT.times { |cp| map[cp] = true if RegexEngine.ctype?(ctype, cp.chr) }
          add_multi_byte(map)
          node.quantifier.allows_none?
        in .sequence?
          @parsed.children(index, forward).each do |child|
            return node.quantifier.allows_none? unless compute_start_desc(child, desc, forward)
          end
          true
        in .alternation?
          all_consumed = !node.quantifier.allows_none?
          @parsed.children(index).each do |child|
            all_consumed = false if compute_start_desc(child, desc, forward)
          end
          !all_consumed
        in .line_start?, .line_end?, .word_boundary?, .not_word_boundary?, .subject_begin?, .subject_end?,
           .reset_start?, .look_ahead?, .look_behind?, .negative_look_ahead?, .negative_look_behind?
          true
        end
      end

      private def skip_offset(desc : StartDesc, quantifier : Quantifier) : Bool
        return false if desc.offset + quantifier.max > UInt8::MAX
        desc.offset += quantifier.max
        true
      end

      # Marks every byte that starts a multi-byte UTF-8 sequence.
      private def add_multi_byte(map : Slice(Bool)) : Nil
        (0b11000000...0b11111000).each { |byte| map[byte] = true }
      end

      private def optimize(first : Int32, last : Int32) : Nil
        return unless @flags.optimize?
        instructions = @program.instructions
        targets = Array(Bool).new(last - first + 1, false)
        (first...last).each do |i|
          inst = instructions[i]
          targets[i + inst.param - first] = true if jump?(inst.op)
        end

        block_begin = first
        while block_begin < last
          block_end = block_begin + 1
          while block_end < last && !jump?(instructions[block_end].op) && !targets[block_end - first]
            block_end += 1
          end
          peephole_optimize(block_begin, block_end)
          block_begin = block_end
        end
      end

      # Moves saves after the assertions on the same character.
      private def peephole_optimize(first : Int32, last : Int32) : Nil
        instructions = @program.instructions
        (first...last - 1).each do |i|
          if instructions[i].op.save? && instructions[i + 1].op >= Op::LineAssertion
            instructions.swap(i, i + 1)
          end
        end
      end

      private def jump?(op : Op) : Bool
        op.jump? || op.split?
      end
    end
  end
end
