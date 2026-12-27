module Calamus::Markdown
  # Renders a `Node` tree as glamour's ANSI renderer does, element by element. :nodoc:
  class Renderer
    # A block being written: its buffer and style, and whether it is flowed through a `MarginWriter`.
    private class Block
      getter buffer = IO::Memory.new
      getter style : StyleBlock
      getter? margin : Bool
      getter? newline : Bool

      def initialize(@style : StyleBlock = StyleBlock.new, @margin = false, @newline = false)
      end
    end

    # A piece of inline content, as glamour's inline elements.
    private abstract class Inline
    end

    # Text, emphasis or strikethrough: the elements that take a style override.
    private class TextInline < Inline
      getter text : String
      getter style : StylePrimitive
      getter emphasis : Array(StylePrimitive)

      def initialize(@text, @style, @emphasis)
      end
    end

    private class CodeInline < Inline
      getter text : String

      def initialize(@text)
      end
    end

    private class LinkInline < Inline
      getter children : Array(Inline)
      getter url : String
      getter? skip_text : Bool
      getter? skip_href : Bool

      def initialize(@children, @url, @skip_text = false, @skip_href = false)
      end
    end

    private class ImageInline < Inline
      getter text : String
      getter url : String
      getter? text_only : Bool

      def initialize(@text, @url, @text_only = false)
      end
    end

    # A link listed under a table, as glamour's `tableLink`.
    private record TableLink, content : String, href : String, image : Bool

    # Stands in for a code line while the blocks around it wrap, when code does not flow: one cell no wrap
    # breaks.
    TOKEN = '\u{E000}'
    # The styled cell a line's padding starts with.
    PAD_CELL = /\A((?:\e\[[0-9;:]*m)*)([^\e])/

    @stack = [] of Block
    @table_links = [] of TableLink
    @table_images = [] of TableLink
    # The code lines tokens stand in for, in order, and how many each block has.
    @code_lines = [] of String
    @code_sizes = [] of Int32
    # For `#layout`, where each top-level block starts and its source line.
    @marks : Array({Int32, Int32})? = nil

    # Code flows at a *word_wrap* of 0: nothing pads the rows, so they give no room to measure.
    def initialize(@styles : StyleConfig, @word_wrap : Int32, @emoji : Bool = false, @fit : CodeFit = CodeFit::Flow)
      @fit = CodeFit::Flow if @word_wrap <= 0
    end

    # Returns *root* rendered.
    def render(root : Node) : String
      output = IO::Memory.new
      walk(root, output)
      output.to_s
    end

    # Returns *root* rendered with its code blocks laid out as the renderer's fit says.
    def layout(root : Node) : Layout
      @marks = [] of {Int32, Int32}
      text = render(root)
      return Layout.new(text, anchors: anchors(text.split('\n'))) if @fit.flow?
      # A `TOKEN` the source itself holds would shift every code line after it.
      if text.count(TOKEN) != @code_lines.size
        return Renderer.new(@styles, @word_wrap, @emoji).layout(root)
      end
      rows = [] of String
      blocks = [] of CodeBlock
      lines = [] of CodeLine
      code = 0
      sizes = @code_sizes.each
      left = 0
      # The final row of each row the text has before code lines wrap.
      moved = [] of Int32
      text.split('\n').each do |line|
        moved << rows.size
        index = line.index(TOKEN)
        unless index
          rows << line
          next
        end
        if left == 0
          blocks << CodeBlock.new(lines) unless lines.empty?
          lines = [] of CodeLine
          size = sizes.next
          left = size.is_a?(Int32) ? size : 1
        end
        tail = line[index + 1..]
        pad = (md = tail.match(PAD_CELL)) ? md[1] + md[2] + (md[1].empty? ? "" : Ansi::RESET) : " "
        entry = CodeLine.new(rows.size, line[0, index], @code_lines[code], 1 + Ansi.width(tail), pad)
        lines << entry
        @fit.wrap? ? rows.concat(entry.wrapped) : rows << entry.whole
        code += 1
        left -= 1
      end
      blocks << CodeBlock.new(lines) unless lines.empty?
      Layout.new(rows.join('\n'), blocks, anchors(rows) { |row| moved[row]? || rows.size })
    end

    private def anchors(rows : Array(String)) : Array({Int32, Int32})
      anchors(rows, &.itself)
    end

    # Returns the anchors of `Layout#anchors` from `@marks`: each on its block's first row with text, leaving out those
    # that do not ascend.
    private def anchors(rows : Array(String), & : Int32 -> Int32) : Array({Int32, Int32})
      found = [] of {Int32, Int32}
      @marks.try &.each do |mark, line|
        row = yield mark
        while row < rows.size && Ansi.strip(rows[row]).blank?
          row += 1
        end
        next if row >= rows.size
        last = found.last?
        found << {row, line} if last.nil? || (row > last[0] && line > last[1])
      end
      found
    end

    # Turns the buffer offsets in `@marks` into rows of the text, before the document *block* is written to *w*. Each
    # block starts its own row, so the parts between the offsets wrap as they do together.
    private def place_marks(w : IO, block : Block) : Nil
      return unless (marks = @marks) && w.is_a?(IO::Memory)
      row = w.to_slice.count('\n'.ord.to_u8)
      from = 0
      buffer = block.buffer.to_slice
      marks.map! do |offset, line|
        row += Markdown.wrap(String.new(buffer[from...offset]), width, " ,.;-+|").count('\n')
        from = offset
        {row, line}
      end
    end

    private def walk(node : Node, output : IO) : Nil
      enter(node, @stack.empty? ? output : current.buffer)
      marks = @marks if node.kind.document?
      node.children.each do |child|
        child.line.try { |line| marks << {current.buffer.pos.to_i, line} } if marks
        walk(child, output)
      end
      exiting = leave(node, node.kind.document? || @stack.empty? ? output : parent.buffer)
      current.buffer << exiting unless @stack.empty?
    end

    # The block stack as glamour's `BlockStack`.
    private def current : Block
      @stack.last? || Block.new
    end

    private def parent : Block
      @stack.size > 1 ? @stack[-2] : Block.new
    end

    private def width : Int32
      used = @stack.sum { |b| b.style.indent.try(&.to_i) || 0 } + 2 * @stack.sum { |b| b.style.margin.try(&.to_i) || 0 }
      used > @word_wrap ? 0 : @word_wrap - used
    end

    private def with_style(child : StylePrimitive) : StylePrimitive
      current.style.primitive.cascade(child, false)
    end

    private def enter(node : Node, w : IO) : Nil
      case node.kind
      in .document?
        push_block(w, @styles.document, margin: true)
      in .heading?
        rules = cascade_blocks(@styles.heading, heading_style(node.level))
        render_text(w, current.style.primitive, "\n") if node.previous
        open_block(w, rules)
        inlines(current.buffer, node.spans, in_table: false)
      in .paragraph?
        if node.inline?
          spans = node.spans
          item = node.parent.not_nil!
          spans = task_spans(spans) if item.kind.item? && node.previous.nil? && task?(item)
          inlines(w, spans, in_table: false)
        else
          w << "\n" if node.previous
          open_block(w, @styles.paragraph)
          inlines(current.buffer, node.spans, in_table: false)
        end
      in .rule?
        base(w, "", @styles.hr)
      in .code?
        w << "\n"
        code_block(w, node)
      in .quote?
        w << "\n"
        push_block(w, current.style.cascade(@styles.block_quote, false), margin: true)
      in .list?
        w << "\n"
        style = @styles.list.block
        style.indent ||= 0_u64
        style.indent = @styles.list.level_indent if node.in_list?
        push_block(w, current.style.cascade(style, false), margin: true, newline: true)
      in .item?
        if checked = task?(node)
          base(w, "", @styles.task.primitive, prefix: checked == :ticked ? @styles.task.ticked : @styles.task.unticked)
        elsif node.parent.try(&.ordered?)
          number = node.parent.not_nil!.children.index(&.same?(node)).not_nil! + node.parent.not_nil!.start
          base(w, "", @styles.enumeration, prefix: node.label || number.to_s)
        else
          base(w, "", @styles.item)
        end
      in .table?
        w << "\n"
        table(w, node)
      in .definitions?
        push_block(w, current.style.cascade(@styles.definition_list, false), margin: true, newline: true)
      in .term?
        w << "\n"
        base(w, "", @styles.definition_term)
      in .description?
        base(w, "", @styles.definition_description)
      in .column?
      end
    end

    # Finishes *node*, writing to *w*, and returns what glamour writes into the current block after it.
    private def leave(node : Node, w : IO) : String
      case node.kind
      in .document?, .quote?, .list?, .definitions?
        finish_block(w)
        ""
      in .heading?
        finish_heading(w)
        ""
      in .paragraph?
        finish_paragraph(w) unless node.inline?
        ""
      in .item?
        last = node.children.last?
        last.try(&.kind.list?) || node.next.nil? ? "" : "\n"
      in .table?
        "\n"
      in .description?
        "\n"
      in .rule?, .code?, .term?, .column?
        ""
      end
    end

    private def heading_style(level : Int32) : StyleBlock
      case level
      when 1 then @styles.h1
      when 2 then @styles.h2
      when 3 then @styles.h3
      when 4 then @styles.h4
      when 5 then @styles.h5
      else        @styles.h6
      end
    end

    private def cascade_blocks(*styles : StyleBlock) : StyleBlock
      styles.reduce(StyleBlock.new) { |acc, s| acc.cascade(s, true) }
    end

    private def cascade_primitives(styles : Enumerable(StylePrimitive)) : StylePrimitive
      styles.reduce(StylePrimitive.new) { |acc, s| acc.cascade(s, true) }
    end

    # `BlockElement#Render`.
    private def push_block(w : IO, style : StyleBlock, margin = false, newline = false) : Nil
      @stack << Block.new(style, margin, newline)
      render_text(w, parent.style.primitive, style.primitive.block_prefix)
      render_text(current.buffer, current.style.primitive, style.primitive.prefix)
    end

    # `ParagraphElement#Render` and `HeadingElement#Render`: a block cascaded from the current one.
    private def open_block(w : IO, rules : StyleBlock) : Nil
      @stack << Block.new(current.style.cascade(rules, false))
      render_text(w, parent.style.primitive, rules.primitive.block_prefix)
      render_text(current.buffer, current.style.primitive, rules.primitive.prefix)
    end

    # `BlockElement#Finish`.
    private def finish_block(w : IO) : Nil
      block = current
      if block.margin?
        place_marks(w, block) if @stack.size == 1
        text = Markdown.wrap(block.buffer.to_s, width, " ,.;-+|")
        margin_write(w, block.style) do |mw|
          mw << text
          mw << "\n" if block.newline?
        end
      else
        parent.buffer << block.buffer.to_s
      end
      render_text(w, block.style.primitive, block.style.primitive.suffix)
      render_text(w, parent.style.primitive, block.style.primitive.block_suffix)
      @stack.pop
    end

    private def finish_paragraph(w : IO) : Nil
      block = current
      rules = block.style
      margin_write(w, rules) do |mw|
        text = block.buffer.to_s
        unless text.strip.empty?
          mw << Markdown.wrap(text.gsub('\n', ' '), width, "")
          mw << "\n"
        end
      end
      render_text(w, rules.primitive, rules.primitive.suffix)
      render_text(w, parent.style.primitive, rules.primitive.block_suffix)
      @stack.pop
    end

    private def finish_heading(w : IO) : Nil
      block = current
      rules = block.style
      margin_write(w, rules) { |mw| mw << Markdown.wrap(block.buffer.to_s, width, "") }
      render_text(w, rules.primitive, rules.primitive.suffix)
      render_text(w, parent.style.primitive, rules.primitive.block_suffix)
      @stack.pop
    end

    # Writes through glamour's `MarginWriter` for *rules* into *w*.
    private def margin_write(w : IO, rules : StyleBlock, &) : Nil
      outer = parent.style.primitive
      token = rules.indent_token || " "
      padding = PaddingWriter.new(w, width) { render_text(w, rules.primitive, " ") }
      indent = IndentWriter.new(padding, rules.indentation) { render_text(w, outer, token) }
      yield indent
      indent.finish
    end

    # `CodeBlockElement#Render`; unless code flows, each line goes out as a `TOKEN` that `#layout` replaces.
    private def code_block(w : IO, node : Node) : Nil
      rules = @styles.code_block
      cur = current.style.primitive
      iw = IndentWriter.new(w, rules.block.indentation) { render_text(w, cur, " ") }
      if @fit.flow?
        code_body(iw, node)
      else
        buffer = IO::Memory.new
        lines = WrapWriter.new(buffer)
        code_body(lines, node)
        lines.finish
        pieces = buffer.to_s.split('\n')
        last = pieces.pop
        if Ansi.width(last) > 0
          pieces << last
          last = ""
        end
        pieces.each { |piece| iw << TOKEN << '\n' }
        iw << last
        @code_lines.concat(pieces)
        @code_sizes << pieces.size unless pieces.empty?
      end
      iw.finish
    end

    # Writes the highlighted lines of the code block *node*, with the block's prefix and suffix.
    private def code_body(w : IO, node : Node) : Nil
      rules = @styles.code_block
      code = node.coded? ? node.code + "\n" : ""
      language = node.language || ""
      cur = current.style.primitive
      chroma = rules.chroma || (Chroma.new unless rules.theme.empty?)
      return base(w, code, rules.block.primitive) unless chroma
      render_text(w, cur, rules.block.primitive.block_prefix)
      Highlighter.new(chroma).highlight(w, code, language)
      render_text(w, cur, rules.block.primitive.block_suffix)
    end

    # Returns :ticked or :unticked when the first paragraph of *item* starts with a task check box.
    private def task?(item : Node) : Symbol?
      first = item.children.first? || return nil
      return nil unless first.kind.paragraph?
      span = first.spans.first? || return nil
      return nil unless span.marks.none?
      if md = span.text.match(/\A\[([ \txX])\](?:[ \t]+|\z)/)
        md[1].in?("x", "X") ? :ticked : :unticked
      end
    end

    private def task_spans(spans : Array(DocUtil::Span)) : Array(DocUtil::Span)
      first = spans.first
      text = first.text.sub(/\A\[[ \txX]\][ \t]*/, "")
      rest = spans[1..]
      text.empty? ? rest : [first.copy_with(text: text)] + rest
    end

    # Writes the inline content *spans* into *w*.
    private def inlines(w : IO, spans : Array(DocUtil::Span), in_table : Bool) : Nil
      to_inlines(spans, in_table).each { |el| render_inline(w, el) }
    end

    private def to_inlines(spans : Array(DocUtil::Span), in_table : Bool) : Array(Inline)
      result = [] of Inline
      each_run(Markdown.linkify(spans)) do |run, target, image|
        if target
          result << (image ? image_inline(run, target, in_table) : link_inline(run, target, in_table))
        else
          result.concat(plain_inlines(run[0]))
        end
      end
      result
    end

    # Yields each run of *spans* that belongs to one link or image, with its target and whether it is an image,
    # and every other span alone, with a `nil` target.
    private def each_run(spans : Array(DocUtil::Span), &) : Nil
      i = 0
      while i < spans.size
        span = spans[i]
        image = span.marks.image?
        target = image || span.marks.link? ? span.target : nil
        j = i + 1
        while target && j < spans.size && spans[j].target == target && (image ? spans[j].marks.image? : spans[j].marks.link?)
          j += 1
        end
        yield spans[i...j], target, image
        i = j
      end
    end

    # Returns whether *run* is a bare URL or address linking to *url*.
    private def autolink?(run : Array(DocUtil::Span), url : String) : Bool
      run.size == 1 && run[0].marks == DocUtil::Mark::Link && Markdown.autolink?(run[0].text, url)
    end

    # Returns the footnote of the link or image *run* in a table.
    private def table_link(run : Array(DocUtil::Span), url : String, image : Bool) : TableLink
      text = run.join(&.text)
      bare = image ? text.empty? : autolink?(run, url)
      TableLink.new(bare ? Markdown.link_domain(url) : text, url, image)
    end

    # Returns what a table cell shows for the link or image *run*: its text and the number of its footnote.
    private def table_label(run : Array(DocUtil::Span), url : String, image : Bool) : String
      link = table_link(run, url, image)
      index = (image ? @table_images : @table_links).index(link)
      index ? "#{link.content}[#{index + 1}]" : link.content
    end

    private def plain_inlines(span : DocUtil::Span) : Array(Inline)
      marks = span.marks
      return [CodeInline.new(span.text).as(Inline)] if marks.code?
      emphasis = [] of StylePrimitive
      emphasis << @styles.strong if marks.bold?
      emphasis << @styles.emph if marks.italic?
      style = marks.struck? ? @styles.strikethrough : @styles.text
      text = @emoji ? Markdown.replace_emoji(span.text) : span.text
      [TextInline.new(text, style, emphasis).as(Inline)]
    end

    private def link_inline(run : Array(DocUtil::Span), url : String, in_table : Bool) : Inline
      if in_table
        label = TextInline.new(table_label(run, url, false), StylePrimitive.new, [] of StylePrimitive)
        return LinkInline.new([label.as(Inline)], url, skip_href: true)
      end
      children = run.flat_map { |s| plain_inlines(s.copy_with(marks: s.marks & ~DocUtil::Mark::Link, target: nil)) }
      return LinkInline.new(children, url) unless autolink?(run, url)
      email = url.starts_with?("mailto:") && !run[0].text.starts_with?("mailto:")
      LinkInline.new(children, url, skip_text: !email, skip_href: email)
    end

    private def image_inline(run : Array(DocUtil::Span), url : String, in_table : Bool) : Inline
      return ImageInline.new(table_label(run, url, true), url, text_only: true) if in_table
      ImageInline.new(run.join(&.text), url)
    end

    private def render_inline(w : IO, el : Inline) : Nil
      case el
      when TextInline
        if el.emphasis.empty?
          base(w, el.text, el.style)
        else
          base_override(w, el.text, el.style, cascade_primitives(el.emphasis))
        end
      when CodeInline
        style = current.style.cascade(@styles.code, false).primitive
        render_text(w, style, style.prefix + el.text + style.suffix)
      when LinkInline
        render_link(w, el)
      when ImageInline
        render_image(w, el)
      end
    end

    # Renders *el* with the style override of its parent: `StyleOverrideRender`.
    private def override_inline(w : IO, el : TextInline, style : StylePrimitive) : Nil
      base_override(w, el.text, el.style, cascade_primitives(el.emphasis + [style]))
    end

    private def render_link(w : IO, el : LinkInline) : Nil
      hyperlink, reset, valid = Markdown.hyperlink(el.url)
      unless el.skip_text?
        el.children.each do |child|
          if child.is_a?(TextInline)
            b = IO::Memory.new
            override_inline(b, child, @styles.link_text)
            w << hyperlink << b << reset
          else
            b = IO::Memory.new
            render_inline(b, child)
            base(w, "#{hyperlink}#{b}#{reset}", @styles.link_text)
          end
        end
      end
      if !el.skip_href? && valid
        base(w, "#{hyperlink}#{Markdown.resolve_url(el.url)}#{reset}", @styles.link, prefix: el.skip_text? ? "" : " ")
      end
    end

    private def render_image(w : IO, el : ImageInline) : Nil
      hyperlink, reset, _ = Markdown.hyperlink(el.url)
      style = @styles.image_text
      style.format = style.format.rchop(" →") if el.text_only?
      base(w, "#{hyperlink}#{el.text}#{reset}", style) unless el.text.empty?
      return if el.text_only?
      base(w, "#{hyperlink}#{Markdown.resolve_url(el.url)}#{reset}", @styles.image, prefix: " ") unless el.url.empty?
    end

    # `TableElement`: the table drawn with lipgloss, then the links of its cells.
    private def table(w : IO, node : Node) : Nil
      rules = @styles.table
      cur = current.style.primitive
      iw = IndentWriter.new(w, rules.block.indentation) { render_text(w, cur, " ") }
      style = with_style(rules.block.primitive)
      render_text(iw, cur, rules.block.primitive.block_prefix)
      render_text(iw, style, rules.block.primitive.prefix)
      iw.finish
      collect_table_links(node)

      cells = node.rows.map do |row|
        row.map do |spans|
          b = IO::Memory.new
          to_inlines(spans, in_table: true).each do |child|
            if child.is_a?(TextInline)
              override_inline(b, child, rules.block.primitive)
            else
              bb = IO::Memory.new
              render_inline(bb, child)
              base(b, bb.to_s, rules.block.primitive)
            end
          end
          b.to_s
        end
      end
      table = if node.header?
                Table.new(cells.first? || [] of String, cells.size > 1 ? cells[1..] : [] of Array(String))
              else
                Table.new([] of String, cells)
              end
      table.width = width
      table.wrap = true
      if bg = @styles.document.primitive.background_color
        table.base_style = Style.new.background(bg)
      end
      aligns = node.aligns
      margin = rules.block.margin
      table.style_func = ->(_row : Int32, col : Int32) do
        st = Style.new.inline(false).margin(0, 1)
        st = st.padding(0, margin.to_i) if margin
        case aligns[col]?
        when DocUtil::Align::Center then st = st.align(Pos::CENTER)
        when DocUtil::Align::End    then st = st.align(Pos::RIGHT).padding_left(0)
        end
        st
      end
      table.border = if (row = rules.row_separator) && (column = rules.column_separator)
                       Border.new(top: row, bottom: row, left: column, right: column, middle: rules.center_separator || "")
                     else
                       Border::NORMAL
                     end
      table.border_top = false
      table.border_left = false
      table.border_right = false
      table.border_bottom = false

      ow = current.buffer
      ow << table.render
      render_text(ow, with_style(rules.block.primitive), rules.block.primitive.suffix)
      render_text(ow, current.style.primitive, rules.block.primitive.block_suffix)
      table_footer(ow)
      @table_links.clear
      @table_images.clear
    end

    private def collect_table_links(node : Node) : Nil
      node.rows.each do |row|
        row.each do |spans|
          each_run(Markdown.linkify(spans)) do |run, target, image|
            next unless target
            link = table_link(run, target, image)
            list = image ? @table_images : @table_links
            list << link unless list.includes?(link)
          end
        end
      end
    end

    private def table_footer(w : IO) : Nil
      return if @table_links.empty? && @table_images.empty?
      term_width = width
      {@table_links, @table_images}.each do |list|
        render_text(w, current.style.primitive, "\n") unless list.empty?
        list.each_with_index do |link, i|
          position = i + 1
          padding = Math.max(list.size.to_s.size - position.to_s.size, 0)
          render_text(w, current.style.primitive, "\n")
          token = " " * padding
          style = @styles.link_text
          if link.image
            token += link.content
            style = @styles.image_text
            style.prefix = "[#{position}]: #{style.prefix}"
          else
            token += "[#{position}]: #{link.content}"
          end
          b = IO::Memory.new
          base(b, token, style)
          link_text = b.to_s
          w << link_text
          render_text(w, current.style.primitive, " ")
          hyperlink, reset, _ = Markdown.hyperlink(link.href)
          max = Math.max(term_width - Ansi.width(link_text) - 1, 0)
          base(w, "#{hyperlink}#{Ansi.truncate(link.href, max, "…")}#{reset}", link.image ? @styles.image : @styles.link)
        end
      end
    end

    # `BaseElement#Render`.
    private def base(w : IO, token : String, style : StylePrimitive, prefix = "") : Nil
      do_render(w, token, prefix, current.style.primitive, with_style(style))
    end

    # `BaseElement#StyleOverrideRender`.
    private def base_override(w : IO, token : String, style : StylePrimitive, override : StylePrimitive) : Nil
      st1 = cascade_primitives({current.style.primitive, override})
      st2 = cascade_primitives({with_style(style), override})
      do_render(w, token, "", st1, st2)
    end

    private def do_render(w : IO, token : String, prefix : String, st1 : StylePrimitive, st2 : StylePrimitive) : Nil
      render_text(w, st1, prefix)
      render_text(w, st1, st2.block_prefix)
      render_text(w, st2, st2.prefix)
      token = Markdown.format_token(st2.format, token) unless st2.format.empty?
      render_text(w, st2, token)
      render_text(w, st2, st2.suffix)
      render_text(w, st1, st2.block_suffix)
    end

    # glamour's `renderText`.
    private def render_text(w : IO, rules : StylePrimitive, s : String) : Nil
      Markdown.render_text(w, rules, s)
    end
  end

  # Writes *s* in the colors and attributes of *rules*, as glamour's `renderText` does. :nodoc:
  def self.render_text(w : IO, rules : StylePrimitive, s : String) : Nil
    return if s.empty?
    s = s.upcase if rules.upper
    s = s.downcase if rules.lower
    s = s.gsub(/\w+/, &.capitalize) if rules.title
    params = [] of String
    rules.color.try { |c| params << (Color.parse?(c).try(&.fg_sgr) || "38;2;0;0;0") }
    rules.background_color.try { |c| params << (Color.parse?(c).try(&.bg_sgr) || "48;2;0;0;0") }
    params << "4" if rules.underline
    params << "1" if rules.bold
    params << "3" if rules.italic
    params << "9" if rules.crossed_out
    params << "7" if rules.inverse
    params << "5" if rules.blink
    if params.empty?
      w << s
    else
      w << "\e[" << params.join(';') << 'm' << s << Ansi::RESET
    end
  end

  # Returns *s* wrapped to *width* cells with the pen carried across line breaks, as `lipgloss.Wrap`
  # (whose closing resets are lost). :nodoc:
  def self.wrap(s : String, width : Int32, breakpoints : String) : String
    io = IO::Memory.new
    WrapWriter.new(io) << Ansi.wrap(s, width, breakpoints)
    io.to_s
  end

  # Returns *token* through a style's format template, whose data is `.text`. :nodoc:
  def self.format_token(format : String, token : String) : String
    format.gsub(/\{\{-?\s*\.text\s*-?\}\}/, token)
  end

  # Returns the OSC 8 sequences that open and close a hyperlink to *url*, and whether the URL is more than a
  # fragment, as glamour's `makeHyperlink`. :nodoc:
  def self.hyperlink(url : String) : {String, String, Bool}
    return {"", "", false} if url.starts_with?('#') && !url[1..].includes?('#')
    id = url.each_byte.reduce(2166136261_u32) { |h, b| (h ^ b) &* 16777619_u32 }
    {"\e]8;id=#{id};#{url}\a", "\e]8;;\a", true}
  end

  # Returns *url* resolved against an empty base URL, as glamour's `resolveRelativeURL`. :nodoc:
  def self.resolve_url(url : String) : String
    return url if url.matches?(/\A[A-Za-z][A-Za-z0-9+.\-]*:/)
    path, sep, rest = url.partition(/[?#]/)
    segments = [] of String
    path.lchop('/').split('/').each do |seg|
      case seg
      when "."  then next
      when ".." then segments.pop?
      else           segments << seg
      end
    end
    segments << "" if path.ends_with?("/.") || path.ends_with?("/..") || path == "." || path == ".."
    "/#{segments.join('/')}#{sep}#{rest}"
  end

  # The URLs and addresses goldmark's linkify extension turns into links.
  URL_PATTERN   = %r{(?:http|https|ftp)://[-a-zA-Z0-9@:%._+~#=]{1,256}\.[a-z]+(?::\d+)?(?:[/#?][-a-zA-Z0-9@:%_+.~#$!?&/=();,'">^{}\[\]`]*)?}
  WWW_PATTERN   = %r{www\.[-a-zA-Z0-9@:%._+~#=]{1,256}\.[a-z]+(?:[/#?][-a-zA-Z0-9@:%_+.~#!?&/=();,'">^{}\[\]`]*)?}
  EMAIL_PATTERN = %r{[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+}

  # The same patterns at the start of a string.
  private URL_START   = /\A#{URL_PATTERN}/
  private WWW_START   = /\A#{WWW_PATTERN}/
  private EMAIL_START = /\A#{EMAIL_PATTERN}/

  # Returns whether a link showing *text* to *url* is an autolink: its text is its URL, or an address or `www.`
  # host it links to. :nodoc:
  def self.autolink?(text : String, url : String) : Bool
    url == text || url == "mailto:#{text}" || (text.starts_with?("www.") && url == "http://#{text}")
  end

  # Returns *spans* with the bare URLs, `www.` hosts and email addresses in their plain text turned into
  # links, as goldmark's linkify extension does. :nodoc:
  def self.linkify(spans : Array(DocUtil::Span)) : Array(DocUtil::Span)
    result = [] of DocUtil::Span
    spans.each do |span|
      if span.marks.link? || span.marks.image? || span.marks.code?
        result << span
        next
      end
      text = span.text
      start = 0
      pos = 0
      while pos < text.bytesize
        if pos == 0 || text.byte_at(pos - 1).unsafe_chr.in?(' ', '(', '\n')
          if found = linkify_at(text, pos)
            stop, url = found
            result << span.copy_with(text: text.byte_slice(start, pos - start)) if pos > start
            result << span.copy_with(text: text.byte_slice(pos, stop - pos), marks: span.marks | DocUtil::Mark::Link, target: url)
            start = pos = stop
            next
          end
        end
        pos += 1
      end
      result << span.copy_with(text: text.byte_slice(start)) if start < text.bytesize
    end
    result
  end

  # Returns where the link starting at byte *pos* of *text* ends, and its URL.
  private def self.linkify_at(text : String, pos : Int32) : {Int32, String}?
    line = text.byte_slice(pos)
    stop = nil
    protocol = ""
    email = false
    if line.starts_with?("http:") || line.starts_with?("https:") || line.starts_with?("ftp:")
      stop = line.match(URL_START).try(&.byte_end(0))
    end
    if stop.nil? && line.starts_with?("www.")
      stop = line.match(WWW_START).try(&.byte_end(0))
      protocol = "http://"
    end
    if stop
      case line.byte_at(stop - 1).unsafe_chr
      when '.'
        stop -= 1
      when ')'
        closing = line.byte_slice(0, stop).count(')') - line.byte_slice(0, stop).count('(')
        stop -= closing if closing > 0
      when ';'
        if md = line.byte_slice(0, stop).match(/&[A-Za-z0-9]+;\z/)
          stop = md.byte_begin(0)
        end
      end
    else
      return nil if line.empty? || (line.byte_at(0).unsafe_chr.ascii? && !line[0].alphanumeric? && !line[0].whitespace?)
      md = line.match(EMAIL_START) || return nil
      stop = md.byte_end(0)
      stop -= 1 if line.byte_at(stop - 1) == '.'.ord
      return nil if stop < line.bytesize && line.byte_at(stop).unsafe_chr.in?('-', '_')
      email = true
    end
    while stop > 1 && line.byte_at(stop - 1).unsafe_chr.in?('?', '!', '.', ',', ':', '*', '_', '~')
      stop -= 1
    end
    label = line.byte_slice(0, stop)
    {pos + stop, email ? "mailto:#{label}" : "#{protocol}#{label}"}
  end

  # Returns the host name of *url*, or "" when it has none. :nodoc:
  def self.link_domain(url : String) : String
    if md = url.match(%r{\A[A-Za-z][A-Za-z0-9+.\-]*://(?:[^@/?#]*@)?(\[[^\]]*\]|[^:/?#]*)})
      md[1].lchop('[').rchop(']')
    else
      ""
    end
  end

  # Returns *text* with each `:shortcode:` goldmark-emoji knows replaced by its emoji. :nodoc:
  def self.replace_emoji(text : String) : String
    text.gsub(/:([A-Za-z0-9_+\-]+):/) { |m, md| Emojis.lookup(md[1]) || m }
  end
end
