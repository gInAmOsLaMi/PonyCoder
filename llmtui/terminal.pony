use "collections"

use @tcgetattr[I32](fd: I32, termios_p: Pointer[U8] tag) if posix
use @tcsetattr[I32](fd: I32, optional_actions: I32, termios_p: Pointer[U8] tag) if posix
use @cfmakeraw[None](termios_p: Pointer[U8] tag) if posix
use @ioctl[I32](fd: I32, request: ULong, ...) if posix

class val KeyChar
  let ch: U8
  new val create(ch': U8) => ch = ch'

primitive KeyEnter
primitive KeyBackspace
primitive KeyDelete
primitive KeyTab
primitive KeyEsc
primitive KeyUp
primitive KeyDown
primitive KeyLeft
primitive KeyRight
primitive KeyHome
primitive KeyEnd
primitive KeyPageUp
primitive KeyPageDown
primitive KeyCtrlC
primitive KeyCtrlD

type KeyEvent is
  ( KeyChar
  | KeyEnter
  | KeyBackspace
  | KeyDelete
  | KeyTab
  | KeyEsc
  | KeyUp
  | KeyDown
  | KeyLeft
  | KeyRight
  | KeyHome
  | KeyEnd
  | KeyPageUp
  | KeyPageDown
  | KeyCtrlC
  | KeyCtrlD
  )

primitive TerminalMode
  """
  Manages POSIX raw terminal mode (`termios`) and queries terminal dimensions (`rows x cols`).
  """
  fun enable_raw(): Array[U8] val =>
    """
    Save current `stdin` termios settings and switch terminal to raw mode.
    """
    let orig = recover iso Array[U8].init(0, 128) end
    let raw = Array[U8].init(0, 128)
    ifdef posix then
      @tcgetattr(0, orig.cpointer())
      @tcgetattr(0, raw.cpointer())
      @cfmakeraw(raw.cpointer())
      @tcsetattr(0, 2, raw.cpointer())
    end
    consume orig

  fun restore_raw(saved: Array[U8] val) =>
    """
    Restore `stdin` termios settings from `saved`.
    """
    ifdef posix then
      if saved.size() >= 64 then
        @tcsetattr(0, 2, saved.cpointer())
      end
    end

  fun size(): (USize, USize) =>
    """
    Query `(rows, cols)` of `stdout` via `TIOCGWINSZ`. Defaults to `(24, 80)` if unavailable.
    """
    ifdef linux then
      let ws = Array[U16].init(0, 4)
      if @ioctl(1, 0x5413, ws.cpointer()) == 0 then
        try
          let r = USize.from[U16](ws(0)?)
          let c = USize.from[U16](ws(1)?)
          if (r > 0) and (c > 0) then
            return (r, c)
          end
        end
      end
    elseif bsd or osx then
      let ws = Array[U16].init(0, 4)
      if @ioctl(1, 0x40087468, ws.cpointer()) == 0 then
        try
          let r = USize.from[U16](ws(0)?)
          let c = USize.from[U16](ws(1)?)
          if (r > 0) and (c > 0) then
            return (r, c)
          end
        end
      end
    end
    (24, 80)

primitive KeyDecoder
  """
  Decodes raw terminal stdin byte chunks into a sequence of typed `KeyEvent` items.
  """
  fun decode(data: Array[U8] box): Array[KeyEvent] val =>
    """
    Parse ANSI/VT100 escape sequences and ASCII control bytes from `data`.
    """
    let out = recover iso Array[KeyEvent] end
    let len = data.size()
    var i: USize = 0

    while i < len do
      try
        let b = data(i)?
        if b == 0x03 then
          out.push(KeyCtrlC)
          i = i + 1
        elseif b == 0x04 then
          out.push(KeyCtrlD)
          i = i + 1
        elseif (b == 0x0D) or (b == 0x0A) then
          out.push(KeyEnter)
          if (b == 0x0D) and ((i + 1) < len) and (data(i + 1)? == 0x0A) then
            i = i + 2
          else
            i = i + 1
          end
        elseif (b == 0x7F) or (b == 0x08) then
          out.push(KeyBackspace)
          i = i + 1
        elseif b == 0x09 then
          out.push(KeyTab)
          i = i + 1
        elseif b == 0x1B then
          if ((i + 2) < len) and (data(i + 1)? == '[') then
            let c2 = data(i + 2)?
            if c2 == 'A' then
              out.push(KeyUp); i = i + 3; continue
            elseif c2 == 'B' then
              out.push(KeyDown); i = i + 3; continue
            elseif c2 == 'C' then
              out.push(KeyRight); i = i + 3; continue
            elseif c2 == 'D' then
              out.push(KeyLeft); i = i + 3; continue
            elseif c2 == 'H' then
              out.push(KeyHome); i = i + 3; continue
            elseif c2 == 'F' then
              out.push(KeyEnd); i = i + 3; continue
            elseif ((i + 3) < len) and (data(i + 3)? == '~') then
              if c2 == '3' then
                out.push(KeyDelete); i = i + 4; continue
              elseif c2 == '5' then
                out.push(KeyPageUp); i = i + 4; continue
              elseif c2 == '6' then
                out.push(KeyPageDown); i = i + 4; continue
              elseif (c2 == '1') or (c2 == '7') then
                out.push(KeyHome); i = i + 4; continue
              elseif (c2 == '4') or (c2 == '8') then
                out.push(KeyEnd); i = i + 4; continue
              end
            end
          end
          out.push(KeyEsc)
          i = i + 1
        elseif (b >= 0x20) and (b <= 0x7E) then
          out.push(KeyChar(b))
          i = i + 1
        else
          i = i + 1
        end
      else
        i = i + 1
      end
    end

    consume out
