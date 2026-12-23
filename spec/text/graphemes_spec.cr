require "../spec_helper"

# Thumbs up with a skin tone (8 bytes), a flag (8 bytes), a red heart with
# VS16 (6 bytes), a family ZWJ sequence (18 bytes) and a decomposed "é"
# (3 bytes), each one character of two cells except "é" (one cell).
private THUMB  = "👍🏽"
private FLAG   = "🇳🇱"
private HEART  = "❤️"
private FAMILY = "👨‍👩‍👧"
private ACUTE  = "é"

private def grapheme_view(text : String) : View
  editor = Editor.new
  editor.open_view(editor.buffers.create("test", text))
end

describe "grapheme clusters" do
  line = "#{THUMB}#{FLAG}#{HEART}#{FAMILY}#{ACUTE}x\n"
  buffer = Buffer.new(line)
  starts = [0, 8, 16, 22, 40, 43, 44]

  it "steps over whole clusters" do
    (0...starts.size - 1).each do |i|
      buffer.char_next(Coord.new(0, starts[i])).should eq Coord.new(0, starts[i + 1])
      buffer.char_prev(Coord.new(0, starts[i + 1])).should eq Coord.new(0, starts[i])
    end
  end

  it "steps from inside a cluster to its neighbours" do
    buffer.char_next(Coord.new(0, 4)).should eq Coord.new(0, 8)
    buffer.char_prev(Coord.new(0, 12)).should eq Coord.new(0, 8)
  end

  it "moves by characters" do
    buffer.offset_coord(Coord.new, CharCount.new(5)).should eq Coord.new(0, 43)
    buffer.offset_coord(Coord.new(0, 43), CharCount.new(-4)).should eq Coord.new(0, 8)
    buffer.offset_coord(Coord.new, CharCount.new(99)).should eq Coord.new(0, 44)
  end

  it "measures display columns as a terminal draws them" do
    cols = [0, 2, 4, 6, 8, 9, 10]
    starts.zip(cols) { |byte, col| buffer.column(Coord.new(0, byte), 8).should eq ColumnCount.new(col) }
    buffer.column(Coord.new(0, 4), 8).should eq ColumnCount.new(0)
    buffer.column_length(0, 8).should eq ColumnCount.new(11)
  end

  it "finds the cluster under a display column" do
    buffer.byte_at_column(DisplayCoord.new(0, 1), 8).should eq ByteCount.new(0)
    buffer.byte_at_column(DisplayCoord.new(0, 5), 8).should eq ByteCount.new(16)
    buffer.byte_at_column(DisplayCoord.new(0, 7), 8).should eq ByteCount.new(22)
    buffer.byte_at_column(DisplayCoord.new(0, 8), 8).should eq ByteCount.new(40)
    buffer.byte_at_column(DisplayCoord.new(0, 9), 8).should eq ByteCount.new(43)
  end

  it "counts characters and widths of ranges" do
    buffer.char_length(Coord.new...Coord.new(0, 44)).should eq CharCount.new(6)
    buffer.column_length(Coord.new...Coord.new(0, 44)).should eq ColumnCount.new(10)
  end

  it "keeps vertical moves on the target column" do
    two = Buffer.new("abcdef\n#{FLAG}#{FLAG}x\n")
    down = two.offset_coord(CoordAndTarget.new(0, 4), 1, 8)
    down.coord.should eq Coord.new(1, 16)
    two.offset_coord(CoordAndTarget.new(0, 3), 1, 8).coord.should eq Coord.new(1, 8)
  end

  it "keeps stray bytes and controls as characters of their own" do
    raw = Buffer.new("\xFF́\ta\n")
    raw.char_next(Coord.new).should eq Coord.new(0, 1)
    raw.char_next(Coord.new(0, 1)).should eq Coord.new(0, 3)
    raw.column(Coord.new(0, 4), 4).should eq ColumnCount.new(4)
  end

  it "describes code point columns as code points" do
    list = SelectionList.parse(buffer, "1.3,1.3", column_type: :codepoint)
    list.main.cursor.should eq Coord.new(0, 8)
    list.describe(column_type: :codepoint).should eq "1.3,1.3"
  end

  it "moves the cursor, erases and selects whole clusters" do
    view = grapheme_view("a#{THUMB}b\n")
    view.run(Actions::MoveCursor.new(:right, count: 2))
    view.selections.main.cursor.should eq Coord.new(0, 9)
    view.run(Actions::MoveCursor.new(:left))
    view.selections.main.cursor.should eq Coord.new(0, 1)
    view.run(Actions::Delete.new(yank: false))
    view.buffer.to_s.should eq "ab\n"

    view = grapheme_view("a#{FAMILY}\n")
    view.run(Actions::Goto.new(:line_end), Actions::EnterInsert.new(:append))
    view.run(Actions::EraseBefore.new, Actions::ExitInsert.new)
    view.buffer.to_s.should eq "a\n"

    view = grapheme_view("#{ACUTE}#{HEART}\n")
    view.run(Actions::EnterInsert.new(:insert), Actions::EraseAfter.new, Actions::ExitInsert.new)
    view.buffer.to_s.should eq "#{HEART}\n"
  end
end
