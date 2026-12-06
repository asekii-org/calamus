module Calamus
  # :nodoc:
  #
  # Path finding shared by the trees of `Buffer#history` and
  # `SelectionHistory#nodes`, whose nodes know only their parent.
  module UndoTree
    # Returns the common ancestor of *from* and *to*, and the ids leading
    # from that ancestor down to *to*, in order. The block returns the
    # parent of an id, or `nil` for the root.
    def self.route(from : Int32, to : Int32, & : Int32 -> Int32?) : {Int32, Array(Int32)}
      ancestors = Set(Int32).new
      id = from
      loop do
        ancestors << id
        parent = yield id
        break unless parent
        id = parent
      end

      path = [] of Int32
      id = to
      until ancestors.includes?(id)
        path << id
        id = (yield id).not_nil!
      end
      {id, path.reverse!}
    end
  end
end
