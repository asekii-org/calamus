require "option_parser"
require "../calamus"

module Calamus
  # The command line of the `calamus` program.
  module CLI
    # Runs the program with *args* and returns its exit status.
    def self.run(args : Array(String)) : Int32
      paging = false
      theme = nil
      config = nil
      plain = false
      output = nil
      args = args.dup

      parser = OptionParser.new do |options|
        options.banner = "Usage: calamus [OPTIONS] [FILE[:LINE[:COLUMN]]...]\n\n" \
                         "Edit files, or read them with --pager. Reads standard input when it is piped or FILE is -.\n"
        options.on("-p", "--pager", "Show documents rendered; q quits") { paging = true }
        options.on("-t THEME", "--theme THEME", "Theme name, YAML theme file or auto") { |value| theme = value }
        options.on("-c FILE", "--config FILE", "Read commands from FILE instead of the config file") { |value| config = value }
        options.on("-n", "--no-config", "Do not read the config file") { plain = true }
        options.on("-v", "--version", "Print the version") { output = "calamus #{VERSION}" }
        options.on("-h", "--help", "Print this help") { output = options.to_s }
      end
      parser.parse(args)
      if message = output
        puts message
        return 0
      end

      piped = args.includes?("-") || (args.empty? && !STDIN.tty?)
      app = App.new(Path[Dir.current], home: Path.home, paging: paging || piped)
      configure(app, config) unless plain
      theme.try { |name| app.theme = name }

      if piped
        text = Pager.drop_overstrikes(STDIN.gets_to_end)
        app.open_text(Ansi.strip(text))
      end
      files = args.reject("-")
      files.each { |file| app.open(*location(file)) }
      # The first file named is the one shown.
      files.first?.try { |file| app.open(*location(file)) } if files.size > 1

      TUI::Program.new(app, alt_screen: true, mouse: true, drag: true, hover: true, drops: true,
        colors: true).run
      0
    rescue TUI::Aborted
      130
    rescue error : OptionParser::Exception | Error | IO::Error | TextEditUtil::BufferError
      STDERR.puts "calamus: #{error.is_a?(IO::Error) ? Calamus.reason(error) : error.message}"
      1
    end

    # Returns the path, line and column that *argument* names. A file whose name ends in numbers wins.
    def self.location(argument : String) : {String, Int32?, Int32}
      if !File.exists?(argument) && (match = argument.match(/\A(.+?):(\d+)(?::(\d+))?\z/))
        line, column = match[2].to_i?, match[3]?.try(&.to_i?)
        return {match[1], line, column || 1} if line
      end
      {argument, nil, 1}
    end

    private def self.configure(app : App, path : String?) : Nil
      unless path
        base = ENV["XDG_CONFIG_HOME"]?.presence || Path.home.join(".config").to_s
        path = File.join(base, "calamus", "config")
        return unless File.exists?(path)
      end
      begin
        app.configure(File.read(path))
      rescue error : Error
        raise Error.new("#{path}: #{error.message}")
      end
    end
  end
end
