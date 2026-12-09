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
        tree = layer.tree
        TreeSitter::Folds.rows(query.query.query, tree.tree.root, tree.source).each do |rows|
          folds << (LineCount.new(rows.begin)...LineCount.new(rows.end + 1))
        end
      end
      folds.to_a.sort! { |a, b| {a.begin, b.end} <=> {b.begin, a.end} }
    end
  end
end
