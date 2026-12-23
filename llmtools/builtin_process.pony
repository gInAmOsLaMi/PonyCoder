use "backpressure"
use "collections"
use "files"
use "json"
use "process"
use "time"

class val RunCommandTool is AsyncToolExecutor
  """
  Executes shell commands inside the workspace directory with configurable timeout and output truncation.
  """
  let _start_auth: StartProcessAuth
  let _backpressure_auth: ApplyReleaseBackpressureAuth
  let _shell_path: FilePath
  let _root: FilePath
  let _env_vars: Array[String] val
  let _default_timeout_ms: U64
  let _max_output_bytes: USize

  new val create(
    auth: AmbientAuth,
    workspace_root: FilePath,
    env_vars: Array[String] val = recover val Array[String] end,
    shell_bin: String = "/bin/sh",
    default_timeout_ms: U64 = 30_000,
    max_output_bytes: USize = 16_384)
  =>
    """
    Create a `run_command` tool authorized to spawn processes inside `workspace_root`.
    """
    _start_auth = StartProcessAuth(auth)
    _backpressure_auth = ApplyReleaseBackpressureAuth(auth)
    _shell_path = FilePath(FileAuth(auth), shell_bin)
    _root = workspace_root
    _env_vars = env_vars
    _default_timeout_ms = default_timeout_ms
    _max_output_bytes = max_output_bytes

  fun spec(): ToolSpec =>
    """
    Return the `run_command` schema specification (requires approval).
    """
    ToolSpec(
      "run_command",
      "Run a shell command inside the workspace root directory and return its exit code, stdout, and stderr.",
      [
        ToolParam("command", "string", "Shell command to execute (e.g. 'ponyc -Dopenssl_3 llmcore')", true)
        ToolParam("timeout_ms", "integer", "Optional command timeout in milliseconds (default 30000)", false)
      ],
      true
    )

  fun execute_async(call: ToolCall, receiver: ToolResultReceiver) =>
    """
    Spawn `/bin/sh -c <command>` inside `_root` with a watchdog timer and bounded output buffers.
    """
    let args =
      try
        call.parse_args()?
      else
        receiver.on_tool_result(ToolResult(call.id, call.name, "Invalid JSON arguments for run_command", true))
        return
      end

    let nav = JSONNav(args)
    let cmd =
      try
        nav("command").as_string()?
      else
        receiver.on_tool_result(ToolResult(call.id, call.name, "Missing required 'command' argument", true))
        return
      end

    if cmd.size() == 0 then
      receiver.on_tool_result(ToolResult(call.id, call.name, "'command' must not be empty", true))
      return
    end

    let timeout_ms: U64 =
      try
        let t = nav("timeout_ms").as_i64()?
        if t > 0 then U64.from[I64](t) else _default_timeout_ms end
      else
        _default_timeout_ms
      end

    let coordinator = _CommandRunCoordinator(call, receiver, timeout_ms, _max_output_bytes)
    let argv: Array[String] val = [_shell_path.path; "-c"; cmd]
    let notify = _CommandProcessNotify(coordinator, _max_output_bytes)

    match StartProcess(
      _start_auth,
      _backpressure_auth,
      consume notify,
      _shell_path,
      argv,
      _env_vars,
      _root)
    | let pm: ProcessMonitor =>
      pm.done_writing()
      coordinator.attach(pm)
    | let err: ProcessError =>
      coordinator.on_start_failed(err.string())
    end

actor _CommandRunCoordinator
  """
  Coordinates process completion vs. timeout expiration so exactly one `ToolResult` is emitted.
  """
  let _call: ToolCall
  let _receiver: ToolResultReceiver
  let _timeout_ms: U64
  let _max_output_bytes: USize
  let _timers: Timers = Timers
  var _pm: (ProcessMonitor | None) = None
  var _finished: Bool = false

  new create(
    call: ToolCall,
    receiver: ToolResultReceiver,
    timeout_ms: U64,
    max_output_bytes: USize)
  =>
    _call = call
    _receiver = receiver
    _timeout_ms = timeout_ms
    _max_output_bytes = max_output_bytes

  be attach(pm: ProcessMonitor) =>
    if _finished then
      pm.dispose()
      return
    end
    _pm = pm
    let delay_ns = _timeout_ms * 1_000_000
    let timer = Timer(_CommandTimeoutNotify(this), delay_ns, 0)
    _timers(consume timer)

  be on_start_failed(err_msg: String) =>
    if _finished then return end
    _finished = true
    _timers.dispose()
    _receiver.on_tool_result(ToolResult(_call.id, _call.name, err_msg, true))

  be on_timeout() =>
    if _finished then return end
    _finished = true
    match _pm
    | let p: ProcessMonitor => p.dispose()
    end
    _timers.dispose()
    _receiver.on_tool_result(
      ToolResult(
        _call.id,
        _call.name,
        "Command timed out after " + _timeout_ms.string() + "ms and was terminated.",
        true
      )
    )

  be on_process_done(
    code_label: String,
    is_err: Bool,
    out_str: String,
    out_truncated: Bool,
    err_str: String,
    err_truncated: Bool)
  =>
    if _finished then return end
    _finished = true
    _timers.dispose()

    let combined = recover iso String(out_str.size() + err_str.size() + 128) end
    combined.append(code_label)
    if out_str.size() > 0 then
      combined.append("\n--- stdout ---\n")
      combined.append(out_str)
      if out_truncated then
        combined.append("\n[stdout truncated at " + _max_output_bytes.string() + " bytes]")
      end
    end
    if err_str.size() > 0 then
      combined.append("\n--- stderr ---\n")
      combined.append(err_str)
      if err_truncated then
        combined.append("\n[stderr truncated at " + _max_output_bytes.string() + " bytes]")
      end
    end

    _receiver.on_tool_result(
      ToolResult(_call.id, _call.name, consume combined, is_err)
    )

class _CommandTimeoutNotify is TimerNotify
  let _coord: _CommandRunCoordinator

  new iso create(coord: _CommandRunCoordinator) =>
    _coord = coord

  fun ref apply(timer: Timer, count: U64): Bool =>
    _coord.on_timeout()
    false

class _CommandProcessNotify is ProcessNotify
  let _coord: _CommandRunCoordinator
  let _max_bytes: USize
  var _stdout: String iso = recover iso String end
  var _stderr: String iso = recover iso String end
  var _out_truncated: Bool = false
  var _err_truncated: Bool = false
  var _delivered: Bool = false

  new iso create(coord: _CommandRunCoordinator, max_bytes: USize) =>
    _coord = coord
    _max_bytes = max_bytes

  fun ref stdout(process: ProcessMonitor ref, data: Array[U8] iso) =>
    let chunk: Array[U8] val = consume data
    if _stdout.size() >= _max_bytes then
      _out_truncated = true
      return
    end
    let remaining = _max_bytes - _stdout.size()
    if chunk.size() <= remaining then
      _stdout.append(chunk)
    else
      _out_truncated = true
      var i: USize = 0
      while i < remaining do
        try _stdout.push(chunk(i)?) end
        i = i + 1
      end
    end

  fun ref stderr(process: ProcessMonitor ref, data: Array[U8] iso) =>
    let chunk: Array[U8] val = consume data
    if _stderr.size() >= _max_bytes then
      _err_truncated = true
      return
    end
    let remaining = _max_bytes - _stderr.size()
    if chunk.size() <= remaining then
      _stderr.append(chunk)
    else
      _err_truncated = true
      var i: USize = 0
      while i < remaining do
        try _stderr.push(chunk(i)?) end
        i = i + 1
      end
    end

  fun ref failed(process: ProcessMonitor ref, err: ProcessError) =>
    if not _delivered then
      _delivered = true
      _coord.on_start_failed(err.string())
    end

  fun ref dispose(process: ProcessMonitor ref, child_exit_status: ProcessExitStatus) =>
    if _delivered then return end
    _delivered = true

    let out_str: String val = _stdout = recover iso String end
    let err_str: String val = _stderr = recover iso String end

    (let code_label: String, let is_err: Bool) =
      match child_exit_status
      | let exited: Exited =>
        ("exit_code: " + exited.exit_code().string(), exited.exit_code() != 0)
      | let signaled: Signaled =>
        ("killed_by_signal: " + signaled.signal().string(), true)
      end

    _coord.on_process_done(
      code_label,
      is_err,
      out_str,
      _out_truncated,
      err_str,
      _err_truncated
    )
