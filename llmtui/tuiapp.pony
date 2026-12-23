use "collections"
use "files"
use "json"
use "net"
use "llmcore"
use "llmtools"
use "llmagent"

use @fork[I32]() if posix
use @execve[I32](path: Pointer[U8] tag, argp: Pointer[Pointer[U8] tag] tag, envp: Pointer[Pointer[U8] tag] tag) if posix
use @waitpid[I32](pid: I32, stat_loc: Pointer[I32] tag, opts: I32) if posix
use @_exit[None](status: I32) if posix

actor PonyCoderTUI is AgentEventListener
  """
  Full-screen interactive Terminal UI actor powered by `llmtui`.
  Supports split-pane sidebar (live task plan + tool history), token counter, scrollback,
  line editing, streaming output, `[y/N]` tool approvals, `.ponycoder.json` config persistence,
  `PONYCODER.md` reload, and `/exit` subshell suspension.
  """
  let _env: Env
  let _client: LLMClient
  let _workspace: FilePath
  var _system_prompt: String
  var _provider: String
  var _base_url: String
  var _api_key: String
  var _model: String
  var _auto_approve: Bool
  var _agent: (CoderAgent | None) = None

  var _saved_termios: Array[U8] val
  let _layout: TUISplitLayout = TUISplitLayout
  let _transcript: Array[String] = Array[String]
  let _sidebar: Array[String] = Array[String]
  var _plan_lines: Array[String] = Array[String]
  var _prompt_tokens: USize = 0
  var _completion_tokens: USize = 0
  var _stream_line: String iso = recover iso String end
  var _streaming: Bool = false
  var _busy: Bool = false
  var _in_subshell: Bool = false
  var _scroll_offset: USize = 0

  var _input_buf: String iso = recover iso String end
  var _cursor_pos: USize = 0
  let _pending_approvals: Array[ToolCall] = Array[ToolCall]
  var _closed: Bool = false

  new create(
    env: Env,
    workspace: FilePath,
    provider: String,
    base_url: String,
    api_key: String,
    model: String,
    auto_approve: Bool = false,
    system_prompt: String = "You are PonyCoder, an expert Pony software engineer. Use the provided tools to inspect files, make edits, and run `ponyc` or tests to verify your work before answering.")
  =>
    """
    Enter alternate screen + raw terminal mode and launch the interactive TUI loop.
    """
    _env = env
    _workspace = workspace
    _provider = provider
    _base_url = base_url
    _api_key = api_key
    _model = model
    _auto_approve = auto_approve
    _system_prompt = system_prompt

    let ca_file = FilePath(FileAuth(env.root), "/etc/ssl/certs/ca-certificates.crt")
    _client = LLMClient(TCPConnectAuth(env.root), ca_file)

    _saved_termios = TerminalMode.enable_raw()
    _env.out.write(Ansi.enter_alt_screen() + Ansi.clear_screen())

    _append_wrapped(Ansi.cyan("Welcome to PonyCoder TUI!"))
    _append_wrapped(Ansi.gray("Enter: send | Up/Down: scroll | Ctrl+C: cancel | /exit: shell | /help | /quit"))

    _rebuild_agent()
    _redraw()
    env.input(recover iso _TUIInputNotify(this) end)

  fun tag _provider_defaults(provider: String): (LLMDriver, ToolProviderKind, String, String) =>
    match provider
    | "openai" =>
      (OpenAIDriver, OpenAIProviderKind, "https://openai.com", "gpt-5.4")
    | "anthropic" =>
      (AnthropicDriver, AnthropicProviderKind, "https://anthropic.com", "claude-sonnet-4-6")
    | "gemini" =>
      (GeminiDriver, GeminiProviderKind, "https://googleapis.com", "gemini-2.5-pro")
    else
      (OllamaDriver, OllamaProviderKind, "http://localhost:11434", "qwen3")
    end

  fun ref _rebuild_agent(): Bool =>
    (let driver, let kind, _, _) = _provider_defaults(_provider)
    let profile =
      try
        LLMConfig
          .base_url(_base_url)
          .api_key(_api_key)
          .model(_model)
          .driver(driver)
          .resolve()?
      else
        _append_wrapped(Ansi.red("[error] Invalid configuration for provider: " + _provider))
        return false
      end

    let ws = _workspace
    let root_auth = _env.root
    let vars = _env.vars
    let registry = recover iso
      BuiltinCodingTools.register_all(ToolRegistry, ws)
        .> register_async(RunCommandTool(root_auth, ws, vars))
    end

    _pending_approvals.clear()
    _busy = false
    _agent = CoderAgent(
      _client,
      profile,
      kind,
      consume registry,
      this,
      _system_prompt
      where auto_approve = _auto_approve
    )
    true

  fun _persist_config(global: Bool = false): Bool =>
    let obj = JSONObject
      .update("provider", _provider)
      .update("model", _model)
      .update("base_url", _base_url)
      .update("api_key", _api_key)
      .update("auto_approve", _auto_approve)

    let text: String = JSONPrinter.print(obj) + "\n"
    try
      let fp =
        if global then
          let vars = _parse_env(_env.vars)
          let home = vars("HOME")?
          FilePath(FileAuth(_env.root), home).join(".ponycoder.json")?
        else
          _workspace.join(".ponycoder.json")?
        end
      match CreateFile(fp)
      | let file: File =>
        file.set_length(0)
        let ok = file.write(text)
        file.dispose()
        ok
      else
        false
      end
    else
      false
    end

  fun ref _reload_project_context() =>
    let candidates: Array[String] val = ["PONYCODER.md"; "AGENTS.md"]
    let base = "You are PonyCoder, an expert Pony software engineer. Use the provided tools to inspect files, make edits, and run `ponyc` or tests to verify your work before answering. For multi-step tasks, use `update_plan` to track subtasks."
    var updated = base
    for name in candidates.values() do
      try
        let fp = _workspace.join(name)?
        if fp.exists() then
          match OpenFile(fp)
          | let file: File =>
            let sz = file.size().min(16_384)
            let raw: String val = file.read_string(sz)
            file.dispose()
            let trimmed = raw.clone()
            trimmed.strip("\r\n ")
            let clean: String val = consume trimmed
            if clean.size() > 0 then
              updated = base + "\n\n## Project Instructions (" + name + ")\n" + clean
              break
            end
          end
        end
      end
    end
    _system_prompt = updated

  be on_raw_input(data: Array[U8] iso) =>
    """
    Decode raw terminal bytes into `KeyEvent` actions and re-render the screen.
    """
    if _closed or _in_subshell then return end
    let chunk: Array[U8] val = consume data
    let events = KeyDecoder.decode(chunk)

    for ev in events.values() do
      match ev
      | KeyCtrlC =>
        if _busy or (_pending_approvals.size() > 0) then
          _pending_approvals.clear()
          _busy = false
          _flush_stream_line()
          _append_wrapped(Ansi.yellow("[Interrupting active turn...]"))
          match _agent
          | let a: CoderAgent => a.cancel()
          end
        else
          _append_wrapped(Ansi.gray("(Idle — type /exit for a subshell, /quit or Ctrl+D to exit)"))
        end
      | KeyCtrlD =>
        _shutdown()
        return
      | KeyUp =>
        _scroll_offset = _scroll_offset + 1
      | KeyDown =>
        if _scroll_offset > 0 then _scroll_offset = _scroll_offset - 1 end
      | KeyPageUp =>
        _scroll_offset = _scroll_offset + 10
      | KeyPageDown =>
        _scroll_offset = if _scroll_offset > 10 then _scroll_offset - 10 else 0 end
      | KeyLeft =>
        if _cursor_pos > 0 then _cursor_pos = _cursor_pos - 1 end
      | KeyRight =>
        if _cursor_pos < _input_buf.size() then _cursor_pos = _cursor_pos + 1 end
      | KeyHome =>
        _cursor_pos = 0
      | KeyEnd =>
        _cursor_pos = _input_buf.size()
      | KeyBackspace =>
        if _cursor_pos > 0 then
          _input_buf.delete(ISize.from[USize](_cursor_pos - 1), 1)
          _cursor_pos = _cursor_pos - 1
        end
      | KeyDelete =>
        if _cursor_pos < _input_buf.size() then
          _input_buf.delete(ISize.from[USize](_cursor_pos), 1)
        end
      | let kc: KeyChar =>
        _input_buf.insert_byte(ISize.from[USize](_cursor_pos), kc.ch)
        _cursor_pos = _cursor_pos + 1
      | KeyEnter =>
        let line: String val = _input_buf = recover iso String end
        _cursor_pos = 0
        _handle_submit(line)
        if _closed or _in_subshell then return end
      end
    end

    _redraw()

  be on_shell_returned() =>
    """
    Restore raw TUI mode and re-attach terminal input after the `/exit` subshell returns.
    """
    _in_subshell = false
    _saved_termios = TerminalMode.enable_raw()
    _env.out.write(Ansi.enter_alt_screen() + Ansi.clear_screen())
    _layout.invalidate()
    _append_wrapped(Ansi.cyan("[Returned to PonyCoder TUI]"))
    _redraw()
    _env.input(recover iso _TUIInputNotify(this) end)

  fun ref _handle_submit(raw_line: String) =>
    if _pending_approvals.size() > 0 then
      let trimmed = raw_line.clone()
      trimmed.strip("\r\n ")
      let ans: String = trimmed.lower()
      try
        let call = _pending_approvals.shift()?
        match _agent
        | let a: CoderAgent =>
          if (ans == "y") or (ans == "yes") then
            _append_wrapped(Ansi.green("[approved] " + call.name))
            a.approve_tool(call.id)
          else
            _append_wrapped(Ansi.red("[denied] " + call.name))
            a.deny_tool(call.id)
          end
        end
      end
      return
    end

    let clean_mut = raw_line.clone()
    clean_mut.strip("\r\n ")
    let clean: String val = consume clean_mut
    if clean.size() == 0 then return end

    _scroll_offset = 0

    if clean.at("/", 0) then
      (let cmd, let arg) = _split_cmd(clean)
      if cmd == "/quit" then
        _shutdown()
        return
      elseif cmd == "/exit" then
        _in_subshell = true
        _env.out.write(Ansi.show_cursor() + Ansi.exit_alt_screen())
        TerminalMode.restore_raw(_saved_termios)
        _env.out.print("[Entering shell — type 'back', 'pc', or press Ctrl+D to return to PonyCoder TUI]")
        _env.input.dispose()
        let vars = _parse_env(_env.vars)
        let shell_bin = vars.get_or_else("SHELL", "/bin/bash")
        _TUIShellRunner(this, _env.root, shell_bin, _env.vars)
        return
      elseif cmd == "/help" then
        _append_wrapped(Ansi.cyan("Commands: /help | /status | /save [global] | /reload | /auto | /cancel | /clear | /model <m> | /provider <p> | /key <k> | /url <u> | /exit (shell) | /quit"))
      elseif cmd == "/status" then
        let kstat = if _api_key.size() > 0 then "set" else "empty" end
        let astat = if _auto_approve then "on" else "off" end
        _append_wrapped(Ansi.cyan("Provider: " + _provider + " | Model: " + _model + " | URL: " + _base_url + " | Key: " + kstat + " | Auto-approve: " + astat))
      elseif cmd == "/save" then
        let is_global = (arg.lower() == "global")
        if _persist_config(is_global) then
          let target = if is_global then "~/.ponycoder.json" else "./.ponycoder.json" end
          _append_wrapped(Ansi.green("Saved configuration to " + target))
        else
          _append_wrapped(Ansi.red("[error] Failed to save configuration file"))
        end
      elseif cmd == "/reload" then
        _reload_project_context()
        if _rebuild_agent() then
          _append_wrapped(Ansi.green("Reloaded agent and PONYCODER.md project context."))
        end
      elseif cmd == "/auto" then
        _auto_approve = not _auto_approve
        match _agent
        | let a: CoderAgent => a.set_auto_approve(_auto_approve)
        end
        _persist_config(false)
        _append_wrapped(Ansi.yellow("Auto-approve: " + if _auto_approve then "ON" else "OFF" end))
      elseif cmd == "/cancel" then
        _pending_approvals.clear()
        _busy = false
        match _agent
        | let a: CoderAgent => a.cancel()
        end
      elseif cmd == "/clear" then
        _transcript.clear()
        _sidebar.clear()
        _plan_lines = Array[String]
        _prompt_tokens = 0
        _completion_tokens = 0
        _pending_approvals.clear()
        match _agent
        | let a: CoderAgent => a.reset()
        end
        _append_wrapped(Ansi.gray("History cleared."))
      elseif cmd == "/model" then
        if arg.size() > 0 then
          _model = arg
          if _rebuild_agent() then
            _persist_config(false)
            _append_wrapped(Ansi.green("Switched model to: " + _model))
          end
        else
          _append_wrapped(Ansi.red("Usage: /model <model_name>"))
        end
      elseif cmd == "/provider" then
        let p: String = arg.lower()
        if (p == "openai") or (p == "anthropic") or (p == "gemini") or (p == "ollama") then
          _provider = p
          (_, _, let d_url, let d_mod) = _provider_defaults(_provider)
          _base_url = d_url
          _model = d_mod
          if _rebuild_agent() then
            _persist_config(false)
            _append_wrapped(Ansi.green("Switched provider to: " + _provider + " (" + _model + ")"))
          end
        else
          _append_wrapped(Ansi.red("Unknown provider. Use: openai | anthropic | gemini | ollama"))
        end
      elseif cmd == "/key" then
        _api_key = arg
        if _rebuild_agent() then
          _persist_config(false)
          _append_wrapped(Ansi.green("API key updated."))
        end
      elseif cmd == "/url" then
        if arg.size() > 0 then
          _base_url = arg
          if _rebuild_agent() then
            _persist_config(false)
            _append_wrapped(Ansi.green("Base URL updated to: " + _base_url))
          end
        else
          _append_wrapped(Ansi.red("Usage: /url <base_url>"))
        end
      else
        _append_wrapped(Ansi.red("Unknown command: " + cmd + " (type /help)"))
      end
      return
    end

    _append_wrapped("")
    _append_wrapped(Ansi.bold(Ansi.blue("You: ")) + clean)
    _busy = true
    match _agent
    | let a: CoderAgent => a.prompt(clean)
    end

  fun ref _shutdown() =>
    if _closed then return end
    _closed = true
    _env.out.write(Ansi.show_cursor() + Ansi.exit_alt_screen())
    TerminalMode.restore_raw(_saved_termios)
    _env.input.dispose()

  be on_agent_token(token: String) =>
    if _closed then return end
    if not _streaming then
      _streaming = true
      _stream_line = recover iso String end
      _stream_line.append("AI: ")
    end
    for ch in token.values() do
      if ch == '\n' then
        let completed: String val = _stream_line = recover iso String end
        _append_wrapped(completed)
      elseif ch != '\r' then
        _stream_line.push(ch)
      end
    end
    _redraw()

  be on_agent_approval_required(call: ToolCall) =>
    if _closed then return end
    _flush_stream_line()
    _pending_approvals.push(call)
    _push_sidebar(Ansi.yellow("[wait] " + call.name))
    _redraw()

  be on_agent_tool_call(call: ToolCall) =>
    if _closed then return end
    _flush_stream_line()
    _append_wrapped(Ansi.yellow("[tool] " + call.name + "(" + call.arguments_json + ")"))
    _push_sidebar(Ansi.cyan("[run]  " + call.name))
    _redraw()

  be on_agent_tool_result(result: ToolResult) =>
    if _closed then return end
    let badge = if result.is_error then Ansi.red("[error]") else Ansi.green("[ok]") end
    _append_wrapped(badge + " " + result.tool_name + " (" + result.output.size().string() + " bytes)")
    let side_badge = if result.is_error then Ansi.red("[err]  ") else Ansi.green("[ok]   ") end
    _push_sidebar(side_badge + result.tool_name)
    _redraw()

  be on_agent_plan_updated(snapshot: String) =>
    if _closed then return end
    _plan_lines = Array[String]
    for line in snapshot.split("\n").values() do
      let clean = line.clone()
      clean.strip("\r ")
      let s: String val = consume clean
      if (s.size() > 0) and (not s.at("##", 0)) then
        _plan_lines.push(Ansi.cyan(s))
      end
    end
    _redraw()

  be on_agent_usage(prompt_tokens: USize, completion_tokens: USize) =>
    if _closed then return end
    _prompt_tokens = prompt_tokens
    _completion_tokens = completion_tokens
    _redraw()

  be on_agent_response(text: String) =>
    if _closed then return end
    _busy = false
    if _streaming then
      _flush_stream_line()
    else
      _append_wrapped("AI: " + text)
    end
    _redraw()

  be on_agent_error(err: String) =>
    if _closed then return end
    _busy = false
    _pending_approvals.clear()
    _flush_stream_line()
    _append_wrapped(Ansi.red("[error] " + err))
    _redraw()

  fun ref _push_sidebar(entry: String) =>
    if _sidebar.size() >= 30 then
      try _sidebar.shift()? end
    end
    _sidebar.push(entry)

  fun ref _flush_stream_line() =>
    if _streaming then
      let rem: String val = _stream_line = recover iso String end
      if rem.size() > 0 then
        _append_wrapped(rem)
      end
      _streaming = false
    end

  fun ref _append_wrapped(line: String) =>
    (_, let cols) = TerminalMode.size()
    let usable = if cols >= 100 then cols - 39 elseif cols > 4 then cols - 2 else 20 end
    let wrapped = TextWrapper.wrap(line, usable)
    for w in wrapped.values() do
      _transcript.push(w)
    end

  fun ref _redraw() =>
    if _closed or _in_subshell then return end
    (let rows, let cols) = TerminalMode.size()

    let display_lines = Array[String](_transcript.size() + 1)
    for l in _transcript.values() do
      display_lines.push(l)
    end
    if _streaming then
      let live: String val = _stream_line.clone()
      if live.size() > 0 then
        display_lines.push(live)
      end
    end

    let combined_sidebar = Array[String](_plan_lines.size() + _sidebar.size() + 1)
    for pl in _plan_lines.values() do
      combined_sidebar.push(pl)
    end
    if (_plan_lines.size() > 0) and (_sidebar.size() > 0) then
      combined_sidebar.push(Ansi.gray("------------------------"))
    end
    for sl in _sidebar.values() do
      combined_sidebar.push(sl)
    end

    let approval_msg: String =
      try
        let next_call = _pending_approvals(0)?
        next_call.name + "(" + next_call.arguments_json + ")"
      else
        ""
      end

    let auto_tag = if _auto_approve then "auto:ON" else "auto:OFF" end
    let busy_tag = if _busy then "BUSY" else "IDLE" end
    let total_tok = _prompt_tokens + _completion_tokens
    let tok_tag = if total_tok > 0 then " | tok:" + total_tok.string() else "" end
    let header_meta: String = _provider + " / " + _model + " | " + auto_tag + " | " + busy_tag + tok_tag
    let input_str: String val = _input_buf.clone()
    let footer =
      if approval_msg.size() > 0 then
        "Type 'y' to approve or 'n' to deny, then press Enter"
      elseif _busy then
        "Streaming... Press Ctrl+C to cancel"
      else
        "Enter: send | Up/Down: scroll | /exit: shell | /help | /quit"
      end

    let frame = _layout.compose(
      rows,
      cols,
      "PonyCoder TUI",
      header_meta,
      display_lines,
      combined_sidebar,
      _scroll_offset,
      approval_msg,
      input_str,
      _cursor_pos,
      footer
    )
    if frame.size() > 0 then
      _env.out.write(frame)
    end

  fun _split_cmd(clean: String): (String, String) =>
    try
      let sp = clean.find(" ")?
      let u_sp = USize.from[ISize](sp)
      let cmd = clean.trim(0, u_sp)
      let arg = clean.trim(u_sp + 1).clone()
      arg.strip()
      (cmd, consume arg)
    else
      (clean, "")
    end

  fun tag _parse_env(raw_vars: Array[String] val): Map[String, String] val =>
    recover val
      let m = Map[String, String]
      for entry in raw_vars.values() do
        try
          let eq = entry.find("=")?
          let u_eq = USize.from[ISize](eq)
          m(entry.trim(0, u_eq)) = entry.trim(u_eq + 1)
        end
      end
      m
    end

actor _TUIShellRunner
  """
  Forks an interactive child shell with `back` and `pc` commands wired to return to `PonyCoderTUI`.
  """
  new create(tui: PonyCoderTUI, auth: AmbientAuth, shell_bin: String, env_vars: Array[String] val) =>
    ifdef posix then
      let file_auth = FileAuth(auth)
      var rc_dir: (FilePath | None) = None
      var exec_bin = shell_bin
      let args = Array[String]
      let child_env = Array[String]

      for v in env_vars.values() do
        child_env.push(v)
      end

      try
        let tmp = FilePath.mkdtemp(file_auth, "ponycoder_sh_")?
        rc_dir = tmp

        if shell_bin.contains("zsh") then
          let zshrc = tmp.join(".zshrc")?
          match CreateFile(zshrc)
          | let f: File =>
            f.write("[ -f \"$HOME/.zshrc\" ] && source \"$HOME/.zshrc\"\nback() { builtin exit; }\npc() { builtin exit; }\n")
            f.dispose()
          end
          child_env.push("ZDOTDIR=" + tmp.path)
          args.push(shell_bin)
          args.push("-i")
        else
          let bash_bin = FilePath(file_auth, "/bin/bash")
          let rcfile = tmp.join("bashrc")?
          match CreateFile(rcfile)
          | let f: File =>
            f.write("[ -f \"$HOME/.bashrc\" ] && source \"$HOME/.bashrc\"\nback() { builtin exit; }\npc() { builtin exit; }\n")
            f.dispose()
          end
          if bash_bin.exists() then
            exec_bin = "/bin/bash"
            args.push("/bin/bash")
            args.push("--rcfile")
            args.push(rcfile.path)
            args.push("-i")
          else
            args.push(shell_bin)
            args.push("-i")
          end
        end
      else
        args.push(shell_bin)
        args.push("-i")
      end

      let argv = Array[Pointer[U8] tag](args.size() + 1)
      for a in args.values() do
        argv.push(a.cstring())
      end
      argv.push(Pointer[U8])

      let envp = Array[Pointer[U8] tag](child_env.size() + 1)
      for v in child_env.values() do
        envp.push(v.cstring())
      end
      envp.push(Pointer[U8])

      let pid = @fork()
      if pid == 0 then
        @execve(exec_bin.cstring(), argv.cpointer(), envp.cpointer())
        @_exit(127)
      elseif pid > 0 then
        var status: I32 = 0
        @waitpid(pid, addressof status, 0)
      end

      match rc_dir
      | let d: FilePath => d.remove()
      end
    end
    tui.on_shell_returned()

class _TUIInputNotify is InputNotify
  let _tui: PonyCoderTUI

  new create(tui: PonyCoderTUI) =>
    _tui = tui

  fun ref apply(data: Array[U8] iso) =>
    _tui.on_raw_input(consume data)

  fun ref dispose() =>
    None
