require "../paint"
require "../render"

module Calamus::Pager
  # How the rendered view shows code lines wider than their block while wrapping is on.
  enum CodeMode
    # Cut into rows that keep the block's indent.
    Wrap
    # Cut at the right edge with a `…`, scrolling while the cursor is in the block.
    Cut
    # Kept on one row that scrolls sideways to the cursor.
    Scroll
    # Like `Scroll`, in a frame at most half the view tall that scrolls to the cursor.
    Box

    # Returns how the renderer lays the code out for this mode.
    def fit : Markdown::CodeFit
      wrap? ? Markdown::CodeFit::Wrap : Markdown::CodeFit::Keep
    end

    # Returns the mode after this one, back to `Wrap` after `Box`.
    def succ : CodeMode
      CodeMode.from_value((value + 1) % CodeMode.values.size)
    end
  end

  # A row of the screen: the buffer line it shows, or -1 for a box frame drawn as *frame*; the columns of that line
  # before its code (*prefix*), the columns hidden after the prefix (*shift*) and the columns shown after them
  # (*room*); the code block it belongs to, -1 for none; and the fold whose box shows it, -1 for none.
  record ScreenRow, line : Int32, prefix : Int32, shift : Int32, room : Int32, block : Int32 = -1,
    frame : String? = nil, fold : Int32 = -1 do
    # Returns the column of the buffer line that column *x* of this row shows.
    def buffer_column(x : Int32) : Int32
      x < @prefix ? x : x + @shift
    end
  end

  alias Paint = Editing::Paint

  # :nodoc:
  def self.paint(text : String, paints : Array(Paint)) : String
    Editing.paint(text, paints)
  end

  # :nodoc:
  def self.width_at(line : String, bytes : Int32) : Int32
    Editing.width_at(line, bytes)
  end

  # :nodoc:
  def self.byte_at(line : String, col : Int32) : Int32
    Editing.byte_at(line, col)
  end
end
