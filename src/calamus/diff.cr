module Calamus
  # Computes edit scripts between two sequences.
  module Diff
    # What a `Step` does to the first sequence.
    enum Op
      Keep
      Add
      Remove
    end

    # A run of *length* elements kept from, added to or removed from the first
    # sequence.
    record Step, op : Op, length : Int32

    # Returns the steps that turn *a* into *b*, comparing elements with `==`.
    #
    # Consecutive steps of the same `Op` are merged. Large inputs that differ
    # widely get a valid but possibly non-minimal script.
    #
    # ```
    # Calamus::Diff.compute("abc".chars, "abd".chars)
    # # => [Step(@op=Keep, @length=2), Step(@op=Remove, @length=1), Step(@op=Add, @length=1)]
    # ```
    def self.compute(a : Indexable, b : Indexable) : Array(Step)
      Myers.new(a, b).run
    end

    # Linear space Myers diff with a cost limit, as in Kakoune's diff.hh.
    private struct Myers(A, B)
      COST_LIMIT = 1000

      enum SnakeOp
        Add
        Del
        RevAdd
        RevDel
      end

      # The diagonal (x, y) -> (u, v); the edit happens before it for Add and
      # Del, after it for RevAdd and RevDel.
      record Snake, x : Int32, y : Int32, u : Int32, v : Int32, op : SnakeOp

      @steps = [] of Step
      @data : Slice(Int32)
      @v1 : Pointer(Int32)
      @v2 : Pointer(Int32)

      def initialize(@a : A, @b : B)
        total = @a.size + @b.size
        max = 2 * total + 1
        @data = Slice(Int32).new(2 * max, 0)
        @v1 = @data.to_unsafe + total
        @v2 = @data.to_unsafe + (max + total)
      end

      def run : Array(Step)
        find_diff(0, @a.size, 0, @b.size)
        @steps
      end

      private def emit(op : Op, length : Int32) : Nil
        return if length == 0
        if (last = @steps.last?) && last.op == op
          @steps[-1] = Step.new(op, last.length + length)
        else
          @steps << Step.new(op, length)
        end
      end

      @[AlwaysInline]
      private def equal?(forward : Bool, a_off : Int32, n : Int32, i : Int32, b_off : Int32, m : Int32, j : Int32) : Bool
        if forward
          @a.unsafe_fetch(a_off + i) == @b.unsafe_fetch(b_off + j)
        else
          @a.unsafe_fetch(a_off + n - 1 - i) == @b.unsafe_fetch(b_off + m - 1 - j)
        end
      end

      private def end_snake(forward : Bool, a_off : Int32, n : Int32, b_off : Int32, m : Int32,
                            v : Pointer(Int32), d : Int32, k : Int32) : Snake
        add = k == -d || (k != d && v[k - 1] < v[k + 1])
        x = add ? v[k + 1] : v[k - 1] + 1
        y = x - k
        u = x
        w = y
        while u < n && w < m && equal?(forward, a_off, n, u, b_off, m, w)
          u += 1
          w += 1
        end
        Snake.new(x, y, u, w, add ? SnakeOp::Add : SnakeOp::Del)
      end

      private def reversed(s : Snake, n : Int32, m : Int32, op : SnakeOp) : Snake
        Snake.new(n - s.u, m - s.v, n - s.x, m - s.y, op)
      end

      private def reverse_op(op : SnakeOp) : SnakeOp
        op.add? ? SnakeOp::RevAdd : SnakeOp::RevDel
      end

      private def middle_snake(a_off : Int32, n : Int32, b_off : Int32, m : Int32) : Snake
        v1 = @v1
        v2 = @v2
        delta = n - m
        odd = delta.odd?
        v1[1] = 0
        v2[1] = 0
        max_d = Math.min((m + n + 1) // 2 + 1, COST_LIMIT)

        max_d.times do |d|
          k1 = -d
          while k1 <= d
            p = end_snake(true, a_off, n, b_off, m, v1, d, k1)
            v1[k1] = p.u
            k2 = -(k1 - delta)
            return p if odd && -(d - 1) <= k2 <= d - 1 && v1[k1] + v2[k2] >= n
            k1 += 2
          end

          k2 = -d
          while k2 <= d
            p = end_snake(false, a_off, n, b_off, m, v2, d, k2)
            v2[k2] = p.u
            k1 = -(k2 - delta)
            return reversed(p, n, m, reverse_op(p.op)) if !odd && -d <= k1 <= d && v1[k1] + v2[k2] >= n
            k2 += 2
          end
        end

        # No minimal path within the cost limit: take the furthest reaching one.
        best = Snake.new(0, 0, 0, 0, SnakeOp::Add)
        k1 = -max_d
        while k1 <= max_d
          p = end_snake(true, a_off, n, b_off, m, v1, max_d, k1)
          v1[k1] = p.u
          best = p if odd && p.u <= n && p.v <= m && p.u + p.v >= best.u + best.v
          k1 += 2
        end
        k2 = -max_d
        while k2 <= max_d
          p = end_snake(false, a_off, n, b_off, m, v2, max_d, k2)
          v2[k2] = p.u
          if !odd && p.u <= n && p.v <= m && p.u + p.v >= best.u + best.v
            best = Snake.new(p.x, p.y, p.u, p.v, reverse_op(p.op))
          end
          k2 += 2
        end
        best.op.rev_add? || best.op.rev_del? ? reversed(best, n, m, best.op) : best
      end

      private def find_diff(beg_a : Int32, end_a : Int32, beg_b : Int32, end_b : Int32) : Nil
        prefix = 0
        while beg_a != end_a && beg_b != end_b && @a.unsafe_fetch(beg_a) == @b.unsafe_fetch(beg_b)
          beg_a += 1
          beg_b += 1
          prefix += 1
        end
        suffix = 0
        while beg_a != end_a && beg_b != end_b && @a.unsafe_fetch(end_a - 1) == @b.unsafe_fetch(end_b - 1)
          end_a -= 1
          end_b -= 1
          suffix += 1
        end
        emit(Op::Keep, prefix)

        len_a = end_a - beg_a
        len_b = end_b - beg_b
        if len_a == 0
          emit(Op::Add, len_b)
        elsif len_b == 0
          emit(Op::Remove, len_a)
        else
          s = middle_snake(beg_a, len_a, beg_b, len_b)
          find_diff(beg_a, beg_a + s.x - (s.op.del? ? 1 : 0),
            beg_b, beg_b + s.y - (s.op.add? ? 1 : 0))
          emit(Op::Add, 1) if s.op.add?
          emit(Op::Remove, 1) if s.op.del?
          emit(Op::Keep, s.u - s.x)
          emit(Op::Add, 1) if s.op.rev_add?
          emit(Op::Remove, 1) if s.op.rev_del?
          find_diff(beg_a + s.u + (s.op.rev_del? ? 1 : 0), end_a,
            beg_b + s.v + (s.op.rev_add? ? 1 : 0), end_b)
        end
        emit(Op::Keep, suffix)
      end
    end
  end
end
