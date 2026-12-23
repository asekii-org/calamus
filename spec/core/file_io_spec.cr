require "../spec_helper"
require "file_utils"

private def with_directory(&)
  directory = File.tempname("calamus-spec")
  Dir.mkdir(directory)
  begin
    yield File.realpath(directory)
  ensure
    FileUtils.rm_rf(directory)
  end
end

private def backdate(path : String) : Nil
  File.touch(path, Time.utc(2001, 2, 3))
end

describe Murmur3 do
  it "passes Kakoune's test_murmur_hash" do
    Murmur3.digest("Hello, World!".to_slice).should eq(0xf816f95b_u32)
    Murmur3.digest(("x" * 28).to_slice).should eq(3551113186_u32)
    Murmur3.digest(Bytes.empty).should eq(2572747774_u32)
  end
end

describe Buffer do
  describe ".decode" do
    it "splits lines and detects a final newline" do
      buffer = Buffer.decode("one\ntwo\n")
      lines_of(buffer).should eq(["one\n", "two\n"])
      buffer.eol_format.should eq(EolFormat::Lf)
      buffer.bom.should eq(ByteOrderMark::None)
      buffer.final_eol.should eq(FinalEol::Present)
      buffer.path.should be_nil
    end

    it "detects a missing final newline" do
      buffer = Buffer.decode("one\ntwo")
      lines_of(buffer).should eq(["one\n", "two\n"])
      buffer.final_eol.should eq(FinalEol::Missing)
    end

    it "decodes empty data as one empty line" do
      buffer = Buffer.decode("")
      lines_of(buffer).should eq(["\n"])
      buffer.final_eol.should eq(FinalEol::IfNotEmpty)
    end

    it "decodes a lone newline as one empty line" do
      buffer = Buffer.decode("\n")
      lines_of(buffer).should eq(["\n"])
      buffer.final_eol.should eq(FinalEol::Present)
    end

    it "stores CRLF line endings as newlines when every line has one" do
      buffer = Buffer.decode("one\r\ntwo\r\n")
      lines_of(buffer).should eq(["one\n", "two\n"])
      buffer.eol_format.should eq(EolFormat::Crlf)
    end

    it "keeps carriage returns when line endings are mixed" do
      buffer = Buffer.decode("one\r\ntwo\n")
      lines_of(buffer).should eq(["one\r\n", "two\n"])
      buffer.eol_format.should eq(EolFormat::Lf)
    end

    it "counts a newline at the start as LF" do
      buffer = Buffer.decode("\n\r\n")
      lines_of(buffer).should eq(["\n", "\r\n"])
      buffer.eol_format.should eq(EolFormat::Lf)
    end

    it "keeps a carriage return before a missing final newline" do
      buffer = Buffer.decode("one\r\ntwo\r")
      lines_of(buffer).should eq(["one\n", "two\r\n"])
      buffer.eol_format.should eq(EolFormat::Crlf)
      buffer.final_eol.should eq(FinalEol::Missing)
    end

    it "removes a UTF-8 byte order mark" do
      buffer = Buffer.decode(Bytes[0xEF, 0xBB, 0xBF, 'a'.ord, '\n'.ord])
      lines_of(buffer).should eq(["a\n"])
      buffer.bom.should eq(ByteOrderMark::Utf8)
    end

    it "decodes a lone byte order mark as an empty buffer" do
      buffer = Buffer.decode("\uFEFF")
      lines_of(buffer).should eq(["\n"])
      buffer.bom.should eq(ByteOrderMark::Utf8)
      buffer.final_eol.should eq(FinalEol::IfNotEmpty)
    end

    it "keeps invalid UTF-8 bytes" do
      buffer = Buffer.decode(Bytes[0xFF, '\n'.ord, 0xC3])
      buffer[0].to_slice.should eq(Bytes[0xFF, '\n'.ord])
      buffer[1].to_slice.should eq(Bytes[0xC3, '\n'.ord])
    end

    it "takes the read-only and undo options" do
      buffer = Buffer.decode("a\n", read_only: true, undo_enabled: false)
      buffer.read_only?.should be_true
      buffer.undo_enabled?.should be_false
    end

    it "starts unmodified with the whole text as one insertion" do
      buffer = Buffer.decode("a\nb\n")
      buffer.modified?.should be_false
      buffer.changes_since(0).to_a.should eq([Change.new(Change::Type::Insert, Coord.new, Coord.new(2))])
    end
  end

  describe "#encode" do
    it "round-trips decoded data" do
      ["", "\n", "a", "a\nb\n", "a\r\nb", "\uFEFFa\r\n", "a\r\nb\n"].each do |data|
        Buffer.decode(data).encode.should eq(data)
      end
    end

    it "writes the requested line endings and byte order mark" do
      buffer = Buffer.new("one\ntwo\n")
      buffer.eol_format = EolFormat::Crlf
      buffer.bom = ByteOrderMark::Utf8
      buffer.encode.should eq("\uFEFFone\r\ntwo\r\n")
    end

    it "drops the last newline when the final newline is missing" do
      buffer = Buffer.new("one\ntwo\n", final_eol: FinalEol::Missing)
      buffer.encode.should eq("one\ntwo")
    end

    it "writes a final newline only for a non-empty buffer when asked" do
      Buffer.new("", final_eol: FinalEol::IfNotEmpty).encode.should eq("")
      Buffer.new("a", final_eol: FinalEol::IfNotEmpty).encode.should eq("a\n")
      Buffer.new("\n\n", final_eol: FinalEol::IfNotEmpty).encode.should eq("\n\n")
    end

    it "writes an empty buffer as a newline by default" do
      Buffer.new("").encode.should eq("\n")
    end

    it "writes to an IO" do
      io = IO::Memory.new
      Buffer.decode("a\r\nb").encode(io)
      io.to_s.should eq("a\r\nb")
    end
  end

  describe ".read" do
    it "reads, decodes and binds a file" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "\uFEFFone\r\ntwo")
        buffer = Buffer.read(path)
        lines_of(buffer).should eq(["one\n", "two\n"])
        buffer.bom.should eq(ByteOrderMark::Utf8)
        buffer.eol_format.should eq(EolFormat::Crlf)
        buffer.final_eol.should eq(FinalEol::Missing)
        buffer.path.should eq(path)
        buffer.modified?.should be_false
        buffer.changed_on_disk?.should be_false
      end
    end

    it "binds the resolved path" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        link = File.join(directory, "link.txt")
        File.symlink(path, link)
        Buffer.read(link).path.should eq(path)
        Buffer.read(File.join(directory, ".", "x", "..", "file.txt")).path.should eq(path)
      end
    end

    it "takes the read-only and undo options" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        buffer = Buffer.read(path, read_only: true, undo_enabled: false)
        buffer.read_only?.should be_true
        buffer.undo_enabled?.should be_false
      end
    end

    it "raises for a missing file" do
      with_directory do |directory|
        expect_raises(File::NotFoundError) { Buffer.read(File.join(directory, "missing")) }
      end
    end

    it "raises for a directory" do
      with_directory do |directory|
        expect_raises(File::Error, "Is a directory") { Buffer.read(directory) }
      end
    end
  end

  describe "#path=" do
    it "binds a file that does not exist yet" do
      with_directory do |directory|
        buffer = Buffer.new("a\n")
        buffer.path = File.join(directory, "sub", "..", "new.txt")
        buffer.path.should eq(File.join(directory, "new.txt"))
        buffer.changed_on_disk?.should be_false
      end
    end

    it "resolves the existing part of the path" do
      with_directory do |directory|
        Dir.mkdir(File.join(directory, "real"))
        File.symlink(File.join(directory, "real"), File.join(directory, "link"))
        buffer = Buffer.new("a\n")
        buffer.path = Path[directory, "link", "new.txt"]
        buffer.path.should eq(File.join(directory, "real", "new.txt"))
      end
    end

    it "counts an existing file as changed until it is read" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        buffer = Buffer.new("a\n")
        buffer.path = path
        buffer.changed_on_disk?.should be_true
      end
    end

    it "unbinds with nil" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        buffer = Buffer.read(path)
        buffer.path = nil
        buffer.path.should be_nil
        buffer.changed_on_disk?.should be_false
      end
    end
  end

  describe "#save" do
    it "writes its own file and marks the buffer saved" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "one\r\ntwo")
        buffer = Buffer.read(path)
        buffer.insert(Coord.new(0, 0), "new ")
        buffer.modified?.should be_true
        buffer.save
        File.read(path).should eq("new one\r\ntwo")
        buffer.modified?.should be_false
        buffer.changed_on_disk?.should be_false
      end
    end

    it "commits the open undo group" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        buffer = Buffer.new("a\n")
        buffer.path = path
        buffer.insert(Coord.new(0, 0), "b")
        buffer.save
        buffer.current_undo_group.empty?.should be_true
        buffer.undo.should be_true
        buffer.modified?.should be_true
      end
    end

    it "creates its own file" do
      with_directory do |directory|
        path = File.join(directory, "new.txt")
        buffer = Buffer.new("a\n")
        buffer.path = path
        buffer.save
        File.read(path).should eq("a\n")
        buffer.changed_on_disk?.should be_false
      end
    end

    it "saves to its own file through another name" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        File.symlink(path, File.join(directory, "link.txt"))
        buffer = Buffer.read(path)
        buffer.insert(Coord.new(0, 0), "b")
        buffer.save(File.join(directory, "link.txt"))
        File.read(path).should eq("ba\n")
        buffer.modified?.should be_false
      end
    end

    it "writes another new file without marking the buffer saved or binding it" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        buffer = Buffer.read(path)
        buffer.insert(Coord.new(0, 0), "b")
        copy = File.join(directory, "copy.txt")
        buffer.save(copy)
        File.read(copy).should eq("ba\n")
        File.read(path).should eq("a\n")
        buffer.path.should eq(path)
        buffer.modified?.should be_true
      end
    end

    it "writes an unbound buffer to a path" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        buffer = Buffer.new("a\n", final_eol: FinalEol::Missing)
        buffer.save(path)
        File.read(path).should eq("a")
        buffer.path.should be_nil
      end
    end

    it "refuses to overwrite another existing file without force" do
      with_directory do |directory|
        other = File.join(directory, "other.txt")
        File.write(other, "keep\n")
        buffer = Buffer.new("a\n")
        expect_raises(File::AlreadyExistsError, "cannot overwrite an existing file without force") do
          buffer.save(other)
        end
        File.read(other).should eq("keep\n")
        buffer.save(other, force: true)
        File.read(other).should eq("a\n")
      end
    end

    it "raises without a path" do
      expect_raises(ArgumentError, "cannot save a buffer without a path") { Buffer.new("a\n").save }
    end

    it "refuses to overwrite the file of a read-only buffer" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        buffer = Buffer.read(path, read_only: true)
        expect_raises(ReadOnlyError, "cannot overwrite the file of a read-only buffer") { buffer.save }
        expect_raises(ReadOnlyError) { buffer.save(path) }
        copy = File.join(directory, "copy.txt")
        buffer.save(copy)
        File.read(copy).should eq("a\n")
      end
    end

    it "overwrites in place, keeping hard links" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        File.link(path, File.join(directory, "hard.txt"))
        buffer = Buffer.read(path)
        buffer.insert(Coord.new(0, 0), "b")
        buffer.save
        File.read(File.join(directory, "hard.txt")).should eq("ba\n")
      end
    end

    it "replaces through a renamed copy, keeping permissions" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        File.chmod(path, 0o640)
        File.link(path, File.join(directory, "hard.txt"))
        buffer = Buffer.read(path)
        buffer.insert(Coord.new(0, 0), "b")
        buffer.save(method: WriteMethod::Replace)
        File.read(path).should eq("ba\n")
        File.read(File.join(directory, "hard.txt")).should eq("a\n")
        File.info(path).permissions.value.should eq(0o640)
        Dir.children(directory).sort.should eq(["file.txt", "hard.txt"])
        buffer.modified?.should be_false
        buffer.changed_on_disk?.should be_false
      end
    end

    it "writes a new file when asked to replace" do
      with_directory do |directory|
        path = File.join(directory, "new.txt")
        Buffer.new("a\n").save(path, method: WriteMethod::Replace)
        File.read(path).should eq("a\n")
        Dir.children(directory).should eq(["new.txt"])
      end
    end

    it "forces writing a file without write permission and restores its permissions" do
      with_directory do |directory|
        WriteMethod.each do |method|
          path = File.join(directory, "#{method}.txt")
          File.write(path, "a\n")
          File.chmod(path, 0o444)
          buffer = Buffer.read(path)
          buffer.insert(Coord.new(0, 0), "b")
          buffer.save(method: method, force: true)
          File.read(path).should eq("ba\n")
          File.info(path).permissions.value.should eq(0o444)
        end
      end
    end

    it "syncs when asked" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        Buffer.new("a\n").save(path, sync: true)
        File.read(path).should eq("a\n")
      end
    end

    it "encodes the saved file" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        buffer = Buffer.new("a\nb\n", eol_format: EolFormat::Crlf, bom: ByteOrderMark::Utf8,
          final_eol: FinalEol::Missing)
        buffer.save(path)
        File.read(path).should eq("\uFEFFa\r\nb")
      end
    end
  end

  describe "#reload" do
    it "replaces the text with the file and marks it saved" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "one\ntwo\n")
        buffer = Buffer.read(path)
        File.write(path, "\uFEFFone\r\nthree")
        backdate(path)
        buffer.changed_on_disk?.should be_true
        buffer.reload
        lines_of(buffer).should eq(["one\n", "three\n"])
        buffer.bom.should eq(ByteOrderMark::Utf8)
        buffer.eol_format.should eq(EolFormat::Crlf)
        buffer.final_eol.should eq(FinalEol::Missing)
        buffer.modified?.should be_false
        buffer.changed_on_disk?.should be_false
      end
    end

    it "undoes as one state" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\nb\nc\n")
        buffer = Buffer.read(path)
        File.write(path, "a\nx\nc\ny\n")
        buffer.reload
        buffer.undo.should be_true
        text_of(buffer).should eq("a\nb\nc\n")
      end
    end

    it "clears the history without undo" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        buffer = Buffer.read(path, undo_enabled: false)
        File.write(path, "b\n")
        buffer.reload
        text_of(buffer).should eq("b\n")
        buffer.undo.should be_false
      end
    end

    it "raises without a path" do
      expect_raises(ArgumentError, "cannot reload a buffer without a path") { Buffer.new("a\n").reload }
    end

    it "raises when the file is gone" do
      with_directory do |directory|
        buffer = Buffer.new("a\n")
        buffer.path = File.join(directory, "missing")
        expect_raises(File::NotFoundError) { buffer.reload }
        text_of(buffer).should eq("a\n")
      end
    end
  end

  describe "#changed_on_disk?" do
    it "is false without a path" do
      Buffer.new("a\n").changed_on_disk?.should be_false
    end

    it "detects changed contents" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        buffer = Buffer.read(path)
        File.write(path, "b\n")
        backdate(path)
        buffer.changed_on_disk?.should be_true
      end
    end

    it "ignores a new modification time with the same contents" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        buffer = Buffer.read(path)
        backdate(path)
        buffer.changed_on_disk?.should be_false
      end
    end

    it "is false once the file is gone" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        buffer = Buffer.read(path)
        File.delete(path)
        buffer.changed_on_disk?.should be_false
      end
    end

    it "is false after the buffer saved over a change" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        buffer = Buffer.read(path)
        File.write(path, "b\n")
        backdate(path)
        buffer.save
        buffer.changed_on_disk?.should be_false
        File.read(path).should eq("a\n")
      end
    end
  end

  describe "#ignore_disk_changes" do
    it "keeps the text and stops reporting the change" do
      with_directory do |directory|
        path = File.join(directory, "file.txt")
        File.write(path, "a\n")
        buffer = Buffer.read(path)
        File.write(path, "b\n")
        backdate(path)
        buffer.ignore_disk_changes
        buffer.changed_on_disk?.should be_false
        text_of(buffer).should eq("a\n")
        File.write(path, "c\n")
        buffer.changed_on_disk?.should be_true
      end
    end

    it "raises without a path" do
      expect_raises(ArgumentError, "cannot check a buffer without a path") { Buffer.new("a\n").ignore_disk_changes }
    end
  end
end
