module Calamus
  class Syntax
    # Returns the lines of the nodes captured as `@fold` by the folds
    # queries of every layer, as exclusive ranges sorted by first line
    # (outer folds first), each spanning several lines.
    #
    # A node ending at the start of a line does not fold that line. Raises
    # `TreeSitter::QueryError` when a folds query does not compile.
    def folds : Array(Range(LineCount, LineCount))
      (@folds ||= find_folds).dup
    end

    @folds : Array(Range(LineCount, LineCount))? = nil

    private def find_folds : Array(Range(LineCount, LineCount))
      folds = Set(Range(LineCount, LineCount)).new
      each_layer do |layer|
        query = layer.language.query(:folds) || next
        query.each_capture(layer.tree.root) do |capture|
          next unless capture.name == "fold"
          node = capture.node
          last = node.end.column.zero? ? node.end.line - 1 : node.end.line
          folds << (node.begin.line...last + 1) if last > node.begin.line
        end
      end
      folds.to_a.sort! { |a, b| a.begin == b.begin ? b.end <=> a.end : a.begin <=> b.begin }
    end
  end
end
