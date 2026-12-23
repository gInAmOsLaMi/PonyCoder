use "files"
use "pony_test"

class \nodoc\ iso _TestSearchFilesTool is UnitTest
  fun name(): String => "SearchFilesTool/wildcard_and_substring_search"

  fun apply(h: TestHelper) ? =>
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_search_test_")?

    try
      let reg = BuiltinCodingTools.register_all(ToolRegistry, tmp_dir)
      h.assert_eq[USize](5, reg.specs().size())

      // Seed two files (one nested)
      reg.dispatch(ToolCall("w1", "write_file", """{"path":"src/actor_a.pony","content":"actor Alpha\n  be ping() => None\n"}"""))
      reg.dispatch(ToolCall("w2", "write_file", """{"path":"src/actor_b.pony","content":"actor Beta\n  fun val helper(): U32 => 42\n"}"""))

      // 1. Wildcard search across nested files
      let wc_res = reg.dispatch(ToolCall("s1", "search_files", """{"query":"fun *helper(): U32"}"""))
      h.assert_false(wc_res.is_error)
      h.assert_true(wc_res.output.contains("src/actor_b.pony:2:   fun val helper(): U32 => 42"))

      // 2. Case-insensitive substring search (`case_sensitive: false`)
      let ci_res = reg.dispatch(ToolCall("s2", "search_files", """{"query":"ACTOR ALPHA","case_sensitive":false}"""))
      h.assert_false(ci_res.is_error)
      h.assert_true(ci_res.output.contains("src/actor_a.pony:1: actor Alpha"))

      // 3. No matches returns clean non-error message
      let none_res = reg.dispatch(ToolCall("s3", "search_files", """{"query":"NonExistentSymbol"}"""))
      h.assert_false(none_res.is_error)
      h.assert_true(none_res.output.contains("No matches found"))
    then
      tmp_dir.remove()
    end
