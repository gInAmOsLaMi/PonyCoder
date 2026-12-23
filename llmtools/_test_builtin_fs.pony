use "files"
use "pony_test"

class \nodoc\ iso _TestBuiltinCodingTools is UnitTest
  fun name(): String => "BuiltinCodingTools/fs_operations"

  fun apply(h: TestHelper) ? =>
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_tools_test_")?

    try
      let reg = BuiltinCodingTools.register_all(ToolRegistry, tmp_dir)
      h.assert_eq[USize](5, reg.specs().size())
      h.assert_false(reg.requires_approval("read_file"))
      h.assert_false(reg.requires_approval("list_dir"))
      h.assert_false(reg.requires_approval("search_files"))
      h.assert_true(reg.requires_approval("write_file"))
      h.assert_true(reg.requires_approval("edit_file"))

      // 1. write_file
      let w_res = reg.dispatch(
        ToolCall("c1", "write_file", """{"path":"hello.pony","content":"line 1\nline 2\nline 3\n"}""")
      )
      h.assert_false(w_res.is_error)

      // 2. read_file (full & sliced)
      let r_full = reg.dispatch(ToolCall("c2", "read_file", """{"path":"hello.pony"}"""))
      h.assert_false(r_full.is_error)
      h.assert_eq[String]("line 1\nline 2\nline 3\n", r_full.output)

      let r_slice = reg.dispatch(
        ToolCall("c3", "read_file", """{"path":"hello.pony","start_line":2,"end_line":2}""")
      )
      h.assert_false(r_slice.is_error)
      h.assert_eq[String]("line 2\n", r_slice.output)

      // 3. edit_file
      let e_res = reg.dispatch(
        ToolCall("c4", "edit_file", """{"path":"hello.pony","old_text":"line 2","new_text":"LINE TWO"}""")
      )
      h.assert_false(e_res.is_error)

      let r_after = reg.dispatch(ToolCall("c5", "read_file", """{"path":"hello.pony"}"""))
      h.assert_eq[String]("line 1\nLINE TWO\nline 3\n", r_after.output)

      // 4. list_dir
      let l_res = reg.dispatch(ToolCall("c6", "list_dir", """{"path":"."}"""))
      h.assert_false(l_res.is_error)
      h.assert_true(l_res.output.contains("hello.pony"))

      // 5. Path traversal protection (`..` rejected)
      let bad_res = reg.dispatch(ToolCall("c7", "read_file", """{"path":"../secret.txt"}"""))
      h.assert_true(bad_res.is_error)
    then
      tmp_dir.remove()
    end
