require "./style"
require "./render/style_fields"
require "./render/style_config"
require "./render/emojis"
require "./render/writers"
require "./render/highlight"
require "./render/tree"
require "./render/layout"
require "./render/renderer"

module Calamus
  # Renders Markdown, reStructuredText, man pages and AsciiDoc for the terminal in glamour's themes.
  module Markdown
    # A markup language `.detect` tells from its input.
    enum Language
      Markdown
      RestructuredText
      Man
      AsciiDoc
    end

    ROFF_START     = /(?m)\A(?:[ \t]*\n)*[.'][ \t]*(?:\\"|[A-Za-z]{1,3}(?:[ \t]|$))/
    MAN_TITLE      = /(?m)^[.'][ \t]*(?:TH|Dd)(?:[ \t]|$)/
    ADOC_TITLE     = /\A(?:\/\/.*\n|[ \t]*\n)*= \S/
    ADOC_ATTRIBUTE = /\A(?:\/\/.*\n|[ \t]*\n)*:([A-Za-z0-9_][\w-]*):(?:[ \t]|\n|\z)/
    ADOC_BLOCK     = /(?m)^\[(?:source|listing|literal|quote|verse|NOTE|TIP|IMPORTANT|CAUTION|WARNING)(?:[,#.%][^\]\n]*)?\]\n(?:-{4,}|={4,}|\.{4,}|_{4,}|\*{4,})$/
    ADOC_MACRO     = /(?:https?:\/\/[^\s\[\]]+|\b(?:link|xref|image|include|kbd|btn):[^\s\[\]]*)\[[^\]\n]*\]/
    ADOC_SECTION   = /(?m)^(={2,6}) \S(?:[^\n]*[^=\s])?[ \t]*$/
    RST_EXPLICIT   = /(?m)^\.\. (?:[A-Za-z][\w:-]*::|_[^:\n]+:|\[[^\]\n]+\]|\|[^|\n]+\|)/
    RST_ROLE       = /(?m)(?:^|[\s(]):[a-z][\w.+-]*:`[^`\n]+`/
    RST_LINK       = /`[^`\n]+ <[^<>\n]+>`__?/
    MD_HEADING     = /(?m)^ {0,3}\#{1,6}(?:[ \t]|$)/
    RST_LITERAL    = /(?m)::\n(?:[ \t]*\n)+[ \t]+\S/
    MD_FENCE       = /(?m)^ {0,3}```/
    ADORNMENT_CHAR = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"

    # Returns the markup language of *input*: a man or mdoc page (roff requests from the start, a `.TH` or `.Dd`
    # among them), AsciiDoc (a leading attribute that is no emoji shortcode counts) or reStructuredText when it shows a
    # construct Markdown has no use for, else Markdown.
    def self.detect(input : String) : Language
      input = input.scrub unless input.valid_encoding?
      return Language::Man if input.matches?(ROFF_START) && input.matches?(MAN_TITLE)
      markdown = input.matches?(MD_HEADING) || input.matches?(MD_FENCE)
      return Language::AsciiDoc if input.matches?(ADOC_TITLE)
      unless markdown
        attribute = input.match(ADOC_ATTRIBUTE)
        return Language::AsciiDoc if attribute && !Emojis.lookup(attribute[1])
        return Language::AsciiDoc if input.matches?(ADOC_BLOCK)
        levels = input.scan(ADOC_SECTION).map(&.[1].size).uniq.size
        return Language::AsciiDoc if levels >= 2 || (levels == 1 && input.matches?(ADOC_MACRO))
      end
      return Language::RestructuredText if input.matches?(RST_EXPLICIT)
      if !markdown && (input.matches?(RST_ROLE) || input.matches?(RST_LINK) || input.matches?(RST_LITERAL) || rst_title?(input))
        return Language::RestructuredText
      end
      Language::Markdown
    end

    MD_FENCED     = /(?m)^ {0,3}(`{3,}|~{3,})[^\n]*\n(?:.*\n)*? {0,3}\1[ \t]*$/
    MD_LINK       = /!?\[[^\]\n]+\]\((?:https?:\/\/|\.{0,2}\/|#|[\w-]+\.[a-z]{2,4}\b)[^)\s]*(?:[ \t]+"[^"\n]*")?\)/
    MD_TABLE      = /(?m)^\|?[ \t]*:?-{3,}:?[ \t]*(?:\|[ \t]*:?-{3,}:?[ \t]*)+\|?[ \t]*$/
    MD_SECTION    = /(?m)^\#{1,6}[ \t]+\S[^\n]*\n[ \t]*\n(?![ \t]*#)/
    MD_LIST       = /(?m)^ {0,3}(?:[-*+]|\d{1,3}[.)])[ \t]+\S/
    MD_INLINE     = /\*\*[^*\s][^*\n]*\*\*|(?<![\w`])`[^`\n]+`(?![\w`])/
    CODE_LINE     = /(?m)^(?:[ \t]*(?:import|from|def|class|func|fn|function|package|use|require|include|const|let|var|return|if|for|while|public|private|struct|enum|module)\b[^\n]*|[^\n]*(?:[;{}]|\)\s*:|=>|->)[ \t]*)$/
    COMMENT_LINE  = /\A(?:[ \t]*(?:\/\/|\/\*|"""|'''|--[ \t]|;;|<!--)|[ \t]+\*(?:[ \t]|\/|$))/
    HASH_LINE     = /\A[ \t]*#/
    LEADING_WORD  = /\A[ \t]*\[?([A-Za-z][\w-]+)/
    INDENTED_LINE = /\A(?:\t| {4,})\S/
    MD_LIST_ITEM  = /\A[ \t]*(?:[-*+]|\d{1,3}[.)])[ \t]/
    KEY_LINE      = /\A[ \t]*(?:-[ \t]+)?["']?[\w.-]+["']?:(?:[ \t]|$)/
    PLAIN_START   = /\A(?:#!|\s*\{|\s*\[\s*[\[{"\d]|diff --git |--- \S|\s*(?:<!--.*?-->\s*)*<(?i:!doctype|html|\?xml|head|body)\b)/

    # Returns whether *text* reads as a document `.markdown` renders: a man or mdoc page, AsciiDoc,
    # reStructuredText, or Markdown showing a closed code fence, a table, or two kinds of other construct
    # (headings, lists, links, emphasis or code spans). Text holding escape sequences, HTML, scripts, JSON, diffs, source code,
    # configuration and logs are not.
    def self.document?(text : String) : Bool
      text = text.scrub unless text.valid_encoding?
      return false if text.includes?('\e') || text.matches?(PLAIN_START)
      language = detect(text)
      return true if language.man?
      prose = text.gsub(MD_FENCED, "")
      raw = prose.lines
      lines = raw.reject(&.blank?)
      return false if lines.empty? || lines.any? { |l| l.size > 5000 } || code?(prose, raw, lines, language.markdown?)
      return true unless language.markdown?
      score = {MD_FENCED, MD_TABLE}.count { |r| text.matches?(r) } * 2
      score += {'=', '-'}.count { |c| setext?(raw, c) }
      score + {MD_LINK, MD_SECTION, MD_LIST, MD_INLINE}.count { |r| text.matches?(r) } >= 2
    end

    # Returns whether *lines* read as a log: at least 20 lines, a quarter of them starting with the same word.
    private def self.log?(lines : Array(String)) : Bool
      return false if lines.size < 20
      words = lines.compact_map { |l| l.match(LEADING_WORD).try(&.[1]) }
      top = words.tally.max_of?(&.[1]) || 0
      top * 4 > lines.size
    end

    # Returns whether *lines* hold a setext heading underlined with *char*: a title starting a block, underlined
    # about as long as itself, not a ruler under a paragraph or a report.
    private def self.setext?(lines : Array(String), char : Char) : Bool
      lines.each_with_index.any? do |line, i|
        next false if i == 0 || (i >= 2 && !lines[i - 2].blank?)
        title = lines[i - 1]
        line = line.rstrip
        next false unless line.size >= 3 && line.each_char.all?(char)
        title = title.strip
        next false if title.empty? || title.includes?('|') || title[0].in?('#', '>', '=', '-', ':') || title.ends_with?(':')
        width = Ansi.width(title)
        line.size <= Math.max(width * 2, width + 8)
      end
    end

    # Returns whether the non-blank *lines* of *prose*, whose lines are *raw*, read as source code, configuration or a log: code lines,
    # comment lines (runs of `#` lines among them), indented lines (when *indentation* counts; reStructuredText
    # and AsciiDoc indent by design), lines repeating a log's leading word or `key: value` lines make up too
    # large a share.
    private def self.code?(prose : String, raw : Array(String), lines : Array(String), indentation : Bool) : Bool
      return true if prose.scan(CODE_LINE).size * 5 > lines.size
      comments = 0
      raw.each_with_index do |line, i|
        next comments += 1 if line.matches?(COMMENT_LINE)
        next unless line.matches?(HASH_LINE)
        before = i > 0 && raw[i - 1].matches?(HASH_LINE)
        after = raw[i + 1]?.try(&.matches?(HASH_LINE)) || false
        comments += 1 if before || after
      end
      return true if comments * 3 > lines.size
      return true if log?(lines)
      return true if indentation && lines.count { |l| l.matches?(INDENTED_LINE) && !l.matches?(MD_LIST_ITEM) } * 20 > lines.size * 7
      lines.count(&.matches?(KEY_LINE)) * 5 > lines.size * 2
    end

    # Returns whether *input* has a section title Markdown cannot write: underlined with a character other than
    # `=` and `-`, or over- and underlined.
    private def self.rst_title?(input : String) : Bool
      lines = input.lines.map(&.rstrip)
      fence = nil
      lines.each_with_index do |line, i|
        # A `~~~` line with code right after it opens a Markdown fence; skip to the line that closes it.
        if f = fence
          fence = nil if line.starts_with?(f)
          next
        end
        if line.starts_with?("~~~") && line.each_char.all?('~') && !lines[i + 1]?.to_s.blank?
          fence = line
          next
        end
        next unless adornment?(line)
        title = lines[i - 1]? if i > 0
        width = title ? Ansi.width(title.strip) : 0
        if title && !title.strip.empty? && !adornment?(title) && line.size >= width &&
           line.size <= Math.max(width * 2, width + 8) && (!line[0].in?('=', '-') || (i >= 2 && lines[i - 2] == line))
          return true
        end
      end
      false
    end

    private def self.adornment?(line : String) : Bool
      line.size >= 3 && ADORNMENT_CHAR.includes?(line[0]) && line.each_char.all?(line[0])
    end

    # Returns the document tree of *input*, parsed as the language `.detect` tells.
    def self.parse(input : String) : Node
      input = input.scrub unless input.valid_encoding?
      root = Node.new(:document)
      case detect(input)
      in .markdown?          then return TreeBuilder.parse(input)
      in .restructured_text? then DocUtil::RestructuredText::Parser.new(RestructuredTextBuilder.new, root).feed(input + "\n")
      in .man?               then DocUtil::Man::Parser.new(ManBuilder.new, root).feed(input + "\n")
      in .ascii_doc?         then DocUtil::AsciiDoc::Parser.new(AsciiDocBuilder.new, root).feed(input + "\n")
      end
      root
    end

    # Returns *input* rendered in *theme*: a bundled theme name or the path of a YAML or JSON theme file.
    #
    # *input* is read as Markdown unless `.detect` tells it is a man page, AsciiDoc or reStructuredText. A *width*
    # above 0 wraps the text to that many columns.
    #
    # Raises `Calamus::Error` when the theme cannot be read or decoded.
    def self.markdown(input : String, theme : String, width : Int32 = 0) : String
      render(parse(input), styles(theme), width)
    end

    # Returns the styles of *theme*: a bundled theme name or the path of a YAML or JSON theme file.
    #
    # Raises `Calamus::Error` when the theme cannot be read or decoded.
    def self.styles(theme : String) : StyleConfig
      StyleConfig.load(theme)
    rescue e : Calamus::Error
      raise Calamus::Error.new("unable to render: #{e.message}")
    end

    # Returns the document *root* rendered with *styles*, wrapped to *width* columns when above 0. :nodoc:
    def self.render(root : Node, styles : StyleConfig, width : Int32) : String
      Renderer.new(styles, width).render(root)
    end

    # Returns *input* highlighted as a code block in *language*, in *theme*.
    #
    # Raises `Calamus::Error` when that theme cannot be read or decoded.
    def self.code(input : String, language : String, theme : String = "dark") : String
      styles = begin
        StyleConfig.load(theme)
      rescue e : Calamus::Error
        raise Calamus::Error.new("unable to create renderer: #{e.message}")
      end
      Renderer.new(styles, 0).render(TreeBuilder.parse("```#{language}\n#{input}\n```"))
    end

    # Returns *input* rendered as unstyled Markdown, 80 columns wide, with emoji shortcodes replaced.
    def self.emoji(input : String) : String
      Renderer.new(StyleConfig.new, 80, emoji: true).render(TreeBuilder.parse(input))
    end
  end
end
