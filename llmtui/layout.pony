use "collections"

class TUISplitLayout
  """
  Split-pane TUI layout engine rendering:
  - Top Header Bar
  - Left Scrollable Chat/Stream Pane + Right Tool/Plan Sidebar (when `cols >= 100`)
  - Optional Inline Approval Banner
  - Bottom Input Prompt & Status Footer
  """
  let _buffer: TUIScreenBuffer = TUIScreenBuffer

  new create() =>
    None

  fun ref invalidate() =>
    _buffer.invalidate()

  fun ref compose(
    rows: USize,
    cols: USize,
    header_title: String,
    header_meta: String,
    transcript_lines: ReadSeq[String] box,
    sidebar_lines: ReadSeq[String] box,
    scroll_offset: USize,
    approval_banner: String,
    input_text: String,
    cursor_pos: USize,
    footer_hint: String)
    : String
  =>
    """
    Assemble all rows into a screen frame and flush only changed rows via `TUIScreenBuffer`.
    """
    let r = if rows < 8 then 8 else rows end
    let c = if cols < 30 then 30 else cols end
    let frame = Array[String](r)

    // Row 1: Header
    let hdr = _pad_or_clip(" " + header_title + "  |  " + header_meta, c)
    frame.push(Ansi.inverse(Ansi.bold(hdr)))

    // Row 2: Divider
    frame.push(Ansi.gray(_repeat("-", c)))

    // Split geometry: show right-hand Tool/Plan sidebar when width >= 100 columns
    let show_sidebar = (c >= 100) and (sidebar_lines.size() > 0)
    let sidebar_w: USize = if show_sidebar then 34 else 0 end
    let left_w: USize = if show_sidebar then (c - sidebar_w - 3) else (c - 1) end

    let has_approval = approval_banner.size() > 0
    let reserved_bottom: USize = if has_approval then 4 else 3 end
    let body_rows: USize = if r > (2 + reserved_bottom) then r - 2 - reserved_bottom else 1 end

    let total_lines = transcript_lines.size()
    let max_scroll = if total_lines > body_rows then total_lines - body_rows else 0 end
    let clamped_scroll = scroll_offset.min(max_scroll)
    let start_idx = max_scroll - clamped_scroll

    var row_idx: USize = 0
    while row_idx < body_rows do
      let line_idx = start_idx + row_idx
      let left_text: String =
        if line_idx < total_lines then
          try " " + transcript_lines(line_idx)? else " " end
        else
          " "
        end

      if show_sidebar then
        let right_text: String =
          if row_idx == 0 then
            Ansi.bold(Ansi.cyan("Tools & Plan"))
          elseif (row_idx - 1) < sidebar_lines.size() then
            try sidebar_lines(row_idx - 1)? else "" end
          else
            ""
          end
        let left_cell = _pad_visible(left_text, left_w + 1)
        let right_cell = _pad_visible(right_text, sidebar_w)
        frame.push(left_cell + Ansi.gray(" | ") + right_cell)
      else
        frame.push(left_text)
      end
      row_idx = row_idx + 1
    end

    // Optional Approval Banner
    if has_approval then
      let banner = _pad_or_clip(" [APPROVE?] " + approval_banner + " [y/N]", c)
      frame.push(Ansi.yellow(Ansi.bold(banner)))
    end

    // Bottom Divider
    frame.push(Ansi.gray(_repeat("-", c)))

    // Input Prompt Row
    let input_row = frame.size() + 1
    let prompt_prefix = if has_approval then "? " else "> " end
    let max_input_vis = if c > 4 then c - 4 else 1 end
    let vis_start = if cursor_pos > max_input_vis then cursor_pos - max_input_vis else 0 end
    let vis_input = input_text.trim(vis_start, vis_start + max_input_vis)
    frame.push(Ansi.cyan(Ansi.bold(prompt_prefix)) + vis_input)

    // Footer Status Bar
    frame.push(Ansi.dim(_pad_or_clip(" " + footer_hint, c)))

    let cursor_col = (3 + (cursor_pos - vis_start)).min(c)
    _buffer.flush(frame, input_row, cursor_col)

  fun _repeat(ch: String, count: USize): String =>
    let out = recover iso String(count) end
    var i: USize = 0
    while i < count do
      out.append(ch)
      i = i + 1
    end
    consume out

  fun _pad_or_clip(s: String, width: USize): String =>
    if s.size() >= width then
      s.trim(0, width)
    else
      let out = recover iso String(width) end
      out.append(s)
      var pad = width - s.size()
      while pad > 0 do
        out.push(' ')
        pad = pad - 1
      end
      consume out
    end

  fun _pad_visible(s: String, width: USize): String =>
    let vis = Ansi.visible_len(s)
    if vis >= width then
      s
    else
      let out = recover iso String(s.size() + (width - vis)) end
      out.append(s)
      var pad = width - vis
      while pad > 0 do
        out.push(' ')
        pad = pad - 1
      end
      consume out
    end
