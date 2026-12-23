use "pony_test"

actor \nodoc\ Main is TestList
  new create(env: Env) =>
    PonyTest(env, this)

  new make() =>
    None

  fun tag tests(test: PonyTest) =>
    test(_TestAnsiHelpers)
    test(_TestKeyDecoder)
    test(_TestTextWrapperAndLayout)

class \nodoc\ iso _TestAnsiHelpers is UnitTest
  fun name(): String => "Ansi/visible_len_ignores_escapes"

  fun apply(h: TestHelper) =>
    let styled = Ansi.bold(Ansi.cyan("Hello"))
    h.assert_eq[USize](5, Ansi.visible_len(styled))
    h.assert_eq[String]("\x1b[4;12H", Ansi.move_to(4, 12))

class \nodoc\ iso _TestKeyDecoder is UnitTest
  fun name(): String => "KeyDecoder/ascii_arrows_and_control_keys"

  fun apply(h: TestHelper) ? =>
    // "hi" + Up arrow (\x1b[A) + Backspace (\x7f) + Enter (\r) + Ctrl+C (\x03)
    let raw: Array[U8] val = ['h'; 'i'; 0x1B; '['; 'A'; 0x7F; 0x0D; 0x03]
    let events = KeyDecoder.decode(raw)
    h.assert_eq[USize](6, events.size())

    match events(0)?
    | let kc: KeyChar => h.assert_eq[U8]('h', kc.ch)
    else
      h.fail("Expected KeyChar 'h'")
    end

    match events(1)?
    | let kc: KeyChar => h.assert_eq[U8]('i', kc.ch)
    else
      h.fail("Expected KeyChar 'i'")
    end

    h.assert_true(events(2)? is KeyUp)
    h.assert_true(events(3)? is KeyBackspace)
    h.assert_true(events(4)? is KeyEnter)
    h.assert_true(events(5)? is KeyCtrlC)

class \nodoc\ iso _TestTextWrapperAndLayout is UnitTest
  fun name(): String => "TUISplitLayout/wrap_sidebar_and_diff_cache"

  fun apply(h: TestHelper) ? =>
    let lines = TextWrapper.wrap("123456789012345", 10)
    h.assert_eq[USize](2, lines.size())
    h.assert_eq[String]("1234567890", lines(0)?)
    h.assert_eq[String]("12345", lines(1)?)

    let layout = TUISplitLayout
    let f1 = layout.compose(
      24,
      110,
      "PonyCoder TUI",
      "ollama / qwen3",
      ["Line 1"; "Line 2"],
      ["[ok] read_file"],
      0,
      "",
      "hello",
      5,
      "Footer"
    )
    h.assert_true(f1.contains("PonyCoder TUI"))
    h.assert_true(f1.contains("Tools & Plan"))
    h.assert_true(f1.contains("[ok] read_file"))
    h.assert_true(f1.contains("hello"))

    // Identical state returns empty string (diff cache suppresses redundant redraw)
    let f2 = layout.compose(
      24,
      110,
      "PonyCoder TUI",
      "ollama / qwen3",
      ["Line 1"; "Line 2"],
      ["[ok] read_file"],
      0,
      "",
      "hello",
      5,
      "Footer"
    )
    h.assert_eq[String]("", f2)
