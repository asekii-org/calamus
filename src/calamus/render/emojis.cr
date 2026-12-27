module Calamus::Markdown
  # The GitHub emoji shortcodes goldmark-emoji knows. :nodoc:
  module Emojis
    # One `shortcode<TAB>hex hex...` line per emoji.
    DATA = {{ read_file("#{__DIR__}/../../../share/emoji.tsv") }}

    @@table : Hash(String, String)? = nil

    # Returns the emoji for *shortcode* (without colons), or `nil` when it is unknown.
    def self.lookup(shortcode : String) : String?
      table[shortcode]?
    end

    private def self.table : Hash(String, String)
      @@table ||= begin
        hash = {} of String => String
        DATA.each_line do |line|
          name, _, codes = line.partition('\t')
          next if codes.empty?
          hash[name] = String.build { |io| codes.split(' ').each { |hex| io << hex.to_i(16).chr } }
        end
        hash
      end
    end
  end
end
