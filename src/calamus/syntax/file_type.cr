module Calamus
  class BufferManager
    # Opens the buffer of the file at *path* as the core `#open` does, and
    # sets its `Options::FILETYPE` to the language its file name,
    # extension or `#!` line names when the buffer sets none itself.
    def open(path : Path | String, *, read_only : Bool = false) : Buffer
      buffer = previous_def
      unless buffer.local?(Options::FILETYPE)
        first = buffer.line_count > 0 ? buffer[0] : nil
        if name = TreeSitter::FileType.detect(buffer.path || path.to_s, first)
          buffer[Options::FILETYPE] = name
        end
      end
      buffer
    end
  end
end
