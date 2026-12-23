use "collections"

primitive TextWrapper
  """
  Wraps multi-line strings to a fixed terminal column width while preserving explicit newlines.
  """
  fun wrap(text: String, width: USize): Array[String] val =>
    """
    Split `text` by `\n` and wrap any line exceeding `width` columns.
    """
    let max_w = if width < 8 then 8 else width end
    let out = recover iso Array[String] end
    let raw_lines: Array[String] val = text.split("\n")

    for line in raw_lines.values() do
      let clean = line.clone()
      clean.strip("\r")
      let s: String val = consume clean
      if s.size() == 0 then
        out.push("")
        continue
      end

      var pos: USize = 0
      while pos < s.size() do
        let remaining = s.size() - pos
        if remaining <= max_w then
          out.push(s.trim(pos))
          break
        else
          out.push(s.trim(pos, pos + max_w))
          pos = pos + max_w
        end
      end
    end

    consume out

class TUIScreenBuffer
  """
  Double-buffered line compositor that compares against the previous frame
  and emits minimal ANSI row updates only for changed lines.
  """
  var _prev_lines: Array[String] = Array[String]
  var _prev_cursor: (USize, USize) = (0, 0)

  new create() =>
    None

  fun ref invalidate() =>
    """
    Force a full redraw on the next `flush` call (e.g. after terminal resize).
    """
    _prev_lines.clear()

  fun ref flush(lines: ReadSeq[String] box, cursor_row: USize, cursor_col: USize): String =>
    """
    Diff `lines` against `_prev_lines` and build an atomic ANSI escape sequence string.
    """
    let count = lines.size()
    let out = recover iso String((count * 80) + 128) end
    var changed = false

    var i: USize = 0
    while i < count do
      try
        let next_line = lines(i)?
        let is_diff =
          if i < _prev_lines.size() then
            _prev_lines(i)? != next_line
          else
            true
          end

        if is_diff then
          if not changed then
            out.append(Ansi.hide_cursor())
            changed = true
          end
          out.append(Ansi.move_to(i + 1, 1))
          out.append(Ansi.clear_line())
          out.append(next_line)
        end
      end
      i = i + 1
    end

    // Clear any leftover rows if terminal shrunk
    while i < _prev_lines.size() do
      if not changed then
        out.append(Ansi.hide_cursor())
        changed = true
      end
      out.append(Ansi.move_to(i + 1, 1))
      out.append(Ansi.clear_line())
      i = i + 1
    end

    // Update cached frame
    _prev_lines = Array[String](count)
    for l in lines.values() do
      _prev_lines.push(l)
    end

    if changed or (_prev_cursor._1 != cursor_row) or (_prev_cursor._2 != cursor_col) then
      _prev_cursor = (cursor_row, cursor_col)
      out.append(Ansi.move_to(cursor_row, cursor_col))
      out.append(Ansi.show_cursor())
      consume out
    else
      ""
    end
