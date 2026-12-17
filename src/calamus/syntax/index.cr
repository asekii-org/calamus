module Calamus
  # A place in a buffer or file: *path* is the name of an open buffer
  # (its path for one bound to a file) or the path of a file below
  # `SyntaxIndex#roots`.
  record SyntaxLocation, path : String, range : Range(Coord, Coord)

  # A call `SyntaxIndex#callers` or `#callees` found: *name* is the
  # calling or called definition (the file name for calls outside every
  # definition), *definition* where it is defined (`nil` for a file), and
  # *calls* the call sites.
  record SyntaxCall, name : String, definition : SyntaxLocation?, calls : Array(SyntaxLocation)

  # The definitions, references and calls of an editor's buffers and of the
  # files below `#roots`, from their languages' `tags.scm` and `locals.scm`.
  #
  # Get it with `Editor#syntax_index`. Each query reads the buffers with a
  # `Buffer#syntax` first, so their unsaved text counts; files are read
  # again when modified. Names defined by a locals query stay in their
  # buffer; tags names match across files by text.
  #
  # ```
  # index = editor.syntax_index
  # index.roots = [Dir.current]
  # index.definitions(buffer, Calamus::Coord.new(3, 8)).first?.try &.path # => "/project/src/lib.cr"
  # ```
  class SyntaxIndex
    getter editor : Editor

    # Returns the directories whose files are indexed besides the
    # buffers; none by default.
    getter roots : Array(String) = [] of String

    @index : TreeSitter::Index
    @configurations = {} of SyntaxLanguage => TreeSitter::Index::Configuration?

    protected def initialize(@editor : Editor)
      @index = new_index
    end

    # Sets the directories whose files are indexed, forgetting the files
    # read so far.
    def roots=(roots : Enumerable(Path | String)) : Array(String)
      @roots = roots.map { |root| File.expand_path(root.to_s) }
      @index = new_index
      @roots
    end

    # Returns the definitions of the name at *coord* in *buffer*: its
    # local definition, else the tags definitions of that name everywhere.
    def definitions(buffer : Buffer, coord : Coord) : Array(SyntaxLocation)
      entry, byte = target(buffer, coord) || return [] of SyntaxLocation
      @index.definitions(entry, byte).map { |found| location(found.entry, found.range) }
    end

    # Returns the occurrences of the name at *coord* in *buffer*, its
    # definitions only with *definitions*.
    def references(buffer : Buffer, coord : Coord, *, definitions : Bool = true) : Array(SyntaxLocation)
      entry, byte = target(buffer, coord) || return [] of SyntaxLocation
      @index.references(entry, byte, definitions).map { |found| location(found.entry, found.range) }
    end

    # Returns, for each definition of the name at *coord* in *buffer*, its
    # language, first line and documentation comment.
    def hover(buffer : Buffer, coord : Coord) : Array(TreeSitter::Index::Hover)
      entry, byte = target(buffer, coord) || return [] of TreeSitter::Index::Hover
      @index.hover(entry, byte)
    end

    # Returns the range of the name at *coord* in *buffer* when it has a
    # definition `#rename` can follow, else `nil`.
    def rename_range(buffer : Buffer, coord : Coord) : Range(Coord, Coord)?
      entry, byte = target(buffer, coord) || return
      range = @index.rename_range(entry, byte) || return
      coord(entry, range.begin)...coord(entry, range.end)
    end

    # Returns the ranges to replace, by path, to rename every occurrence
    # of the name at *coord* in *buffer* to *name*, or `nil` when the name
    # has no definition. `Actions::Rename` applies them.
    def rename(buffer : Buffer, coord : Coord, name : String) : Hash(String, Array(Range(Coord, Coord)))?
      entry, byte = target(buffer, coord) || return
      edits = @index.rename(entry, byte, name) || return
      edits.to_h do |owner, list|
        {owner.path, list.map { |edit| coord(owner, edit.range.begin)...coord(owner, edit.range.end) }}
      end
    end

    # Returns the definitions whose name holds the characters of *query* in
    # order, ignoring case, with their kind (`"function"`, `"class"`): the
    # buffers' first.
    def symbols(query : String) : Array({String, String, SyntaxLocation})
      sync
      @index.symbols(query).map { |entry, tag| {tag.name, tag.kind, location(entry, tag.range)} }
    end

    # Returns the definitions calling the name at *coord* in *buffer*,
    # with their call sites (`@reference.call` tags).
    def callers(buffer : Buffer, coord : Coord) : Array(SyntaxCall)
      entry, byte = target(buffer, coord) || return [] of SyntaxCall
      name = @index.name(entry, byte) || return [] of SyntaxCall
      @index.incoming_calls(name).map do |call|
        tag = call.tag
        calls = call.ranges.map { |range| location(call.entry, range) }
        SyntaxCall.new(tag.try(&.name) || File.basename(call.entry.path), tag.try { |found| location(call.entry, found.range) }, calls)
      end
    end

    # Returns the definitions the innermost definition around *coord* in
    # *buffer* calls, with the call sites in it.
    def callees(buffer : Buffer, coord : Coord) : Array(SyntaxCall)
      entry, byte = target(buffer, coord) || return [] of SyntaxCall
      around = entry.tags.select { |tag| tag.definition? && tag.range.begin <= byte < tag.range.end }
        .min_by? { |tag| tag.range.size } || return [] of SyntaxCall
      @index.outgoing_calls(entry, around.range).compact_map do |call|
        tag = call.tag || next
        SyntaxCall.new(tag.name, location(call.entry, tag.range), call.ranges.map { |range| location(entry, range) })
      end
    end

    private def new_index : TreeSitter::Index
      TreeSitter::Index.new(@roots) { |name| SyntaxLanguage[name]?.try { |language| configuration(language) } }
    end

    private def configuration(language : SyntaxLanguage) : TreeSitter::Index::Configuration?
      @configurations.put_if_absent(language) do
        tags = language.tags
        locals = language.query(:locals).try(&.query.query)
        TreeSitter::Index::Configuration.new(language.name, language.grammar, tags, locals) if tags || locals
      end
    end

    # Records the buffers with a syntax tree and forgets the others.
    private def sync : Nil
      names = Set(String).new
      @editor.buffers.each do |buffer|
        name = buffer.name || next
        tree = buffer.syntax.try(&.tree) || next
        language = buffer.syntax.not_nil!.language
        configuration = configuration(language) || next
        @index.open(name, configuration, tree.tree, tree.string)
        names << name
      end
      @index.open_paths.each { |path| @index.close(path) unless names.includes?(path) }
    end

    private def target(buffer : Buffer, coord : Coord) : {TreeSitter::Index::Entry, Int32}?
      sync
      name = buffer.name || return
      tree = buffer.syntax.try(&.tree) || return
      entry = @index.entry(name) || return
      {entry, tree.source.byte(coord)}
    end

    private def location(entry : TreeSitter::Index::Entry, range : Range(Int32, Int32)) : SyntaxLocation
      SyntaxLocation.new(entry.path, coord(entry, range.begin)...coord(entry, range.end))
    end

    private def coord(entry : TreeSitter::Index::Entry, byte : Int32) : Coord
      Coord.new(entry.point(byte))
    end
  end

  class Editor
    # Returns the index of definitions and references over the editor's
    # buffers and the files below its roots.
    getter syntax_index : SyntaxIndex { SyntaxIndex.new(self) }
  end
end
