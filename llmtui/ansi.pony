primitive Ansi
  """
  Zero-dependency ANSI/VT100 terminal escape sequence helpers for cursor control,
  alternate screen buffer, colors, and text attributes.
  """
  fun _csi(): String =>
    String.from_utf32(0x1B) + "["

  // Screen & cursor management
  fun enter_alt_screen(): String => _csi() + "?1049h"
  fun exit_alt_screen(): String => _csi() + "?1049l"
  fun clear_screen(): String => _csi() + "2J"
  fun clear_line(): String => _csi() + "2K"
  fun hide_cursor(): String => _csi() + "?25l"
  fun show_cursor(): String => _csi() + "?25h"

  fun move_to(row: USize, col: USize): String =>
    """
    Move cursor to 1-based `(row, col)`.
    """
    _csi() + row.string() + ";" + col.string() + "H"

  // Text attributes
  fun reset(): String => _csi() + "0m"
  fun bold(text: String): String => _csi() + "1m" + text + reset()
  fun dim(text: String): String => _csi() + "2m" + text + reset()
  fun inverse(text: String): String => _csi() + "7m" + text + reset()

  // Foreground colors
  fun cyan(text: String): String => _csi() + "36m" + text + reset()
  fun green(text: String): String => _csi() + "32m" + text + reset()
  fun yellow(text: String): String => _csi() + "33m" + text + reset()
  fun red(text: String): String => _csi() + "31m" + text + reset()
  fun blue(text: String): String => _csi() + "34m" + text + reset()
  fun gray(text: String): String => _csi() + "90m" + text + reset()

  fun visible_len(s: String): USize =>
    """
    Count visible character columns in `s`, ignoring ANSI CSI escape sequences.
    """
    var count: USize = 0
    var state: U8 = 0 // 0 = normal, 1 = saw ESC (0x1B), 2 = inside CSI (\x1b[...)
    for ch in s.values() do
      if state == 1 then
        if ch == '[' then
          state = 2
        else
          state = 0
        end
      elseif state == 2 then
        if (ch >= 0x40) and (ch <= 0x7E) then
          state = 0
        end
      elseif ch == 0x1B then
        state = 1
      else
        count = count + 1
      end
    end
    count
