use "files"
use "pony_test"

class \nodoc\ iso _TestRunCommandTool is UnitTest
  fun name(): String => "RunCommandTool/exec_and_exit_code"

  fun apply(h: TestHelper) ? =>
    h.long_test(2_000_000_000)
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_cmd_test_")?

    let tool = RunCommandTool(h.env.root, tmp_dir, h.env.vars)
    let reg = ToolRegistry .> register_async(tool)

    let receiver = _CmdTestReceiver(h, tmp_dir)
    reg.dispatch_async(
      ToolCall("cmd_1", "run_command", """{"command":"printf 'hello from shell'"}"""),
      receiver
    )

actor _CmdTestReceiver is ToolResultReceiver
  let _h: TestHelper
  let _tmp_dir: FilePath

  new create(h: TestHelper, tmp_dir: FilePath) =>
    _h = h
    _tmp_dir = tmp_dir

  be on_tool_result(result: ToolResult) =>
    _h.assert_false(result.is_error)
    _h.assert_eq[String]("cmd_1", result.call_id)
    _h.assert_true(result.output.contains("exit_code: 0"))
    _h.assert_true(result.output.contains("hello from shell"))
    _tmp_dir.remove()
    _h.complete(true)

class \nodoc\ iso _TestRunCommandTimeout is UnitTest
  fun name(): String => "RunCommandTool/kills_hung_process_on_timeout"

  fun apply(h: TestHelper) ? =>
    h.long_test(3_000_000_000)
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_timeout_test_")?

    let tool = RunCommandTool(h.env.root, tmp_dir, h.env.vars)
    let reg = ToolRegistry .> register_async(tool)

    let receiver = _TimeoutTestReceiver(h, tmp_dir)
    reg.dispatch_async(
      ToolCall("cmd_timeout", "run_command", """{"command":"sleep 10","timeout_ms":150}"""),
      receiver
    )

actor _TimeoutTestReceiver is ToolResultReceiver
  let _h: TestHelper
  let _tmp_dir: FilePath

  new create(h: TestHelper, tmp_dir: FilePath) =>
    _h = h
    _tmp_dir = tmp_dir

  be on_tool_result(result: ToolResult) =>
    _h.assert_true(result.is_error)
    _h.assert_true(result.output.contains("timed out"))
    _tmp_dir.remove()
    _h.complete(true)

class \nodoc\ iso _TestRunCommandTruncation is UnitTest
  fun name(): String => "RunCommandTool/truncates_large_output"

  fun apply(h: TestHelper) ? =>
    h.long_test(2_000_000_000)
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_trunc_test_")?

    // Cap output at 32 bytes
    let tool = RunCommandTool(h.env.root, tmp_dir, h.env.vars, "/bin/sh", 5_000, 32)
    let reg = ToolRegistry .> register_async(tool)

    let receiver = _TruncTestReceiver(h, tmp_dir)
    reg.dispatch_async(
      ToolCall("cmd_trunc", "run_command", """{"command":"printf '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ'"}"""),
      receiver
    )

actor _TruncTestReceiver is ToolResultReceiver
  let _h: TestHelper
  let _tmp_dir: FilePath

  new create(h: TestHelper, tmp_dir: FilePath) =>
    _h = h
    _tmp_dir = tmp_dir

  be on_tool_result(result: ToolResult) =>
    _h.assert_false(result.is_error)
    _h.assert_true(result.output.contains("[stdout truncated at 32 bytes]"))
    _h.assert_false(result.output.contains("ABCDEFGHIJKLMNOPQRSTUVWXYZ"))
    _tmp_dir.remove()
    _h.complete(true)
