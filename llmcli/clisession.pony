use "collections"
use "constrained_types"
use "files"
use "net"
use "signals"
use "llmcore"
use "llmtools"
use "llmagent"
use "llmtui"

actor CoderCLI is AgentEventListener
  """
  Terminal REPL, TUI launcher, and headless one-shot CLI actor managing `CoderAgent` lifecycle,
  persistent config (`.ponycoder.json`), `PONYCODER.md` project context, streaming output,
  tool approval prompts, `Ctrl+C` (`SIGINT`) cancellation, subshell suspension, and slash commands.
  """
  let _env: Env
  let _client: LLMClient
  let _workspace: FilePath
  let _one_shot_prompt: (String | None)
  var _provider: String
  var _base_url: String
  var _api_key: String
  var _model: String
  var _agent: (CoderAgent | None) = None
  var _sigint_handler: (SignalHandler | None) = None
  var _agent_busy: Bool = false
  var _streamed_any: Bool = false
  var _in_subshell: Bool = false
  var _auto_approve: Bool = false
  let _pending_approvals: Array[String] = Array[String]

  new create(env: Env, workspace_dir: String = ".") =>
    """
    Initialize the CLI from CLI arguments, persistent config files, and environment variables.
    Launches full-screen TUI by default unless `-p` (headless) or `--cli` (plain REPL) is passed.
    """
    _env = env
    let opts = CLIArgParser.parse(env.args)
    _one_shot_prompt = opts.one_shot_prompt

    let resolved_dir = if opts.workspace_dir != "." then opts.workspace_dir else workspace_dir end
    _workspace = FilePath(FileAuth(env.root), resolved_dir)

    let vars = _parse_env(env.vars)
    let stored = CLIConfigStore.load(env.root, _workspace, vars)

    let raw_prov = vars.get_or_else("PONYCODER_PROVIDER", stored.provider)
    _provider = if raw_prov.size() > 0 then raw_prov.lower() else "ollama" end

    _api_key = vars.get_or_else("PONYCODER_API_KEY", stored.api_key)

    (_, _, let default_url, let default_model) = _provider_defaults(_provider)
    let raw_url = vars.get_or_else("PONYCODER_BASE_URL", stored.base_url)
    _base_url = if raw_url.size() > 0 then raw_url else default_url end

    let raw_model = vars.get_or_else("PONYCODER_MODEL", stored.model)
    _model = if raw_model.size() > 0 then raw_model else default_model end

    _auto_approve = opts.auto_approve or stored.auto_approve

    let ca_file = FilePath(FileAuth(env.root), "/etc/ssl/certs/ca-certificates.crt")
    _client = LLMClient(TCPConnectAuth(env.root), ca_file)

    if _one_shot_prompt is None then
      let sys_prompt = ProjectContextLoader.build_system_prompt(_workspace)
      PonyCoderTUI(env, _workspace, _provider, _base_url, _api_key, _model, _auto_approve, sys_prompt)
      return
    end

    if not _rebuild_agent() then
      if _one_shot_prompt isnt None then
        _env.exitcode(1)
      end
      return
    end

    match MakeConstrained[U32, HandleableSignalValidator](Sig.int())
    | let sig: HandleableSignal =>
      _sigint_handler = SignalHandler(SignalAuth(env.root), _CLISigIntNotify(this), sig)
    end

    match _one_shot_prompt
    | let p: String =>
      if p.size() == 0 then
        _env.err.print("[error] Empty prompt passed to -p")
        _dispose_signals()
        _env.exitcode(1)
        return
      end
      _agent_busy = true
      match _agent
      | let a: CoderAgent => a.prompt(p)
      end
    else
      _env.out.print("PonyCoder ready [" + _provider + " / " + _model + "] (streaming)")
      _env.out.print("Type a coding task, Ctrl+C to cancel a turn, /exit for a subshell, /quit to exit, or /help.")
      _print_prompt()
      env.input(recover iso _CLIInputNotify(this) end)
    end

  fun ref _dispose_signals() =>
    match _sigint_handler
    | let sh: SignalHandler =>
      sh.dispose(SignalAuth(_env.root))
      _sigint_handler = None
    end

  be on_sigint() =>
    """
    Handle `Ctrl+C` (`SIGINT`): cancel an active agent turn or pending tool approval cleanly.
    """
    if _in_subshell then return end

    if _one_shot_prompt isnt None then
      _agent_busy = false
      match _agent
      | let a: CoderAgent => a.cancel()
      end
      _dispose_signals()
      _env.exitcode(130)
      return
    end

    if _agent_busy or (_pending_approvals.size() > 0) then
      _pending_approvals.clear()
      _agent_busy = false
      _env.out.print("\n[Interrupting active turn...]")
      match _agent
      | let a: CoderAgent => a.cancel()
      end
    else
      _env.out.print("\n(Idle — type a prompt, /exit for a subshell, or /quit to exit)")
      _print_prompt()
    end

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
        _env.err.print("[error] Invalid configuration for provider: " + _provider)
        return false
      end

    let ws = _workspace
    let root_auth = _env.root
    let vars = _env.vars
    let registry = recover iso
      BuiltinCodingTools.register_all(ToolRegistry, ws)
        .> register_async(RunCommandTool(root_auth, ws, vars))
    end

    let sys_prompt = ProjectContextLoader.build_system_prompt(ws)
    _pending_approvals.clear()
    _agent_busy = false
    _agent = CoderAgent(
      _client,
      profile,
      kind,
      consume registry,
      this,
      sys_prompt
      where auto_approve = _auto_approve
    )
    true

  fun _persist_config(global: Bool = false): Bool =>
    let cfg = StoredCLIConfig(_provider, _model, _base_url, _api_key, _auto_approve)
    try
      let fp =
        if global then
          let vars = _parse_env(_env.vars)
          let home = vars("HOME")?
          FilePath(FileAuth(_env.root), home).join(".ponycoder.json")?
        else
          _workspace.join(".ponycoder.json")?
        end
      CLIConfigStore.save(fp, cfg)
    else
      false
    end

  be submit_line(raw_line: String) =>
    """
    Process a single line of user input (approval answer, slash command, or prompt).
    """
    if _in_subshell then return end

    if _pending_approvals.size() > 0 then
      let trimmed = raw_line.clone()
      trimmed.strip("\r\n ")
      let answer: String = trimmed.lower()
      try
        let call_id = _pending_approvals.shift()?
        match _agent
        | let a: CoderAgent =>
          if (answer == "y") or (answer == "yes") then
            a.approve_tool(call_id)
          else
            a.deny_tool(call_id)
          end
        end
        if _pending_approvals.size() > 0 then
          _env.out.write("[approve next?] [y/N]: ")
        end
      end
      return
    end

    (let kind, let arg) = CLICommandParser.parse(raw_line)
    if kind == "prompt" then
      if arg.size() == 0 then
        _print_prompt()
        return
      end
      _streamed_any = false
      _agent_busy = true
      match _agent
      | let a: CoderAgent => a.prompt(arg)
      else
        _agent_busy = false
        _env.err.print("[error] Agent not initialized")
        _print_prompt()
      end
    else
      _handle_command(kind, arg)
    end

  be on_shell_returned() =>
    """
    Re-attach terminal input and resume PonyCoder after the interactive subshell returns.
    """
    _in_subshell = false
    _env.out.print("\n[Returned to PonyCoder]")
    _print_prompt()
    _env.input(recover iso _CLIInputNotify(this) end)

  fun ref _handle_command(cmd: String, arg: String) =>
    if cmd == "/quit" then
      _env.out.print("Goodbye.")
      _dispose_signals()
      _env.input.dispose()
      return
    elseif cmd == "/exit" then
      _in_subshell = true
      _env.out.print("[Entering shell — type 'back', 'pc', or press Ctrl+D to return to PonyCoder]")
      _env.input.dispose()
      let vars = _parse_env(_env.vars)
      let shell_bin = vars.get_or_else("SHELL", "/bin/bash")
      _InteractiveShellRunner(this, _env.root, shell_bin, _env.vars)
      return
    elseif cmd == "/help" then
      _env.out.print(
        """
        Commands:
          /help                 Show this help message
          /status               Show active provider, model, endpoint, and approval mode
          /save [global]        Save current settings to ./.ponycoder.json (or ~/.ponycoder.json)
          /reload               Reload PONYCODER.md project instructions
          /auto                 Toggle auto-approval for destructive tools (write/edit/run)
          /cancel               Cancel an active request or tool loop (same as Ctrl+C)
          /clear                Reset conversation history
          /model <name>         Switch active model (e.g. /model gpt-5.4-mini)
          /provider <name>      Switch provider (openai | anthropic | gemini | ollama)
          /key <api_key>        Update API key at runtime
          /url <base_url>       Override endpoint base URL
          /exit                 Drop into an interactive shell ('back', 'pc', or Ctrl+D returns)
          /quit                 Terminate PonyCoder completely
        """
      )
    elseif cmd == "/status" then
      let key_status = if _api_key.size() > 0 then "set" else "empty" end
      let auto_status = if _auto_approve then "on" else "off" end
      _env.out.print(
        "Provider: " + _provider +
        " | Model: " + _model +
        " | URL: " + _base_url +
        " | API Key: " + key_status +
        " | Auto-Approve: " + auto_status
      )
    elseif cmd == "/save" then
      let is_global = (arg.lower() == "global")
      if _persist_config(is_global) then
        let target = if is_global then "~/.ponycoder.json" else "./.ponycoder.json" end
        _env.out.print("Saved configuration to " + target)
      else
        _env.err.print("[error] Failed to save configuration file")
      end
    elseif cmd == "/reload" then
      if _rebuild_agent() then
        _env.out.print("Reloaded agent and PONYCODER.md project context.")
      end
    elseif cmd == "/auto" then
      _auto_approve = not _auto_approve
      match _agent
      | let a: CoderAgent => a.set_auto_approve(_auto_approve)
      end
      _persist_config(false)
      let state = if _auto_approve then "ON (auto-approving all tools)" else "OFF (prompting for destructive tools)" end
      _env.out.print("Auto-approve: " + state)
    elseif cmd == "/cancel" then
      _pending_approvals.clear()
      _agent_busy = false
      match _agent
      | let a: CoderAgent => a.cancel()
      end
      return
    elseif cmd == "/clear" then
      _pending_approvals.clear()
      match _agent
      | let a: CoderAgent => a.reset()
      end
      _env.out.print("Conversation history cleared.")
    elseif cmd == "/model" then
      if arg.size() > 0 then
        _model = arg
        if _rebuild_agent() then
          _persist_config(false)
          _env.out.print("Switched model to: " + _model)
        end
      else
        _env.err.print("Usage: /model <model_name>")
      end
    elseif cmd == "/provider" then
      let chosen: String = arg.lower()
      if (chosen == "openai") or (chosen == "anthropic") or (chosen == "gemini") or (chosen == "ollama") then
        _provider = chosen
        (_, _, let def_url, let def_model) = _provider_defaults(_provider)
        _base_url = def_url
        _model = def_model
        if _rebuild_agent() then
          _persist_config(false)
          _env.out.print("Switched provider to: " + _provider + " (" + _model + ")")
        end
      else
        _env.err.print("Unknown provider. Choose: openai, anthropic, gemini, or ollama")
      end
    elseif cmd == "/key" then
      _api_key = arg
      if _rebuild_agent() then
        _persist_config(false)
        _env.out.print("API key updated.")
      end
    elseif cmd == "/url" then
      if arg.size() > 0 then
        _base_url = arg
        if _rebuild_agent() then
          _persist_config(false)
          _env.out.print("Base URL updated to: " + _base_url)
        end
      else
        _env.err.print("Usage: /url <base_url>")
      end
    else
      _env.err.print("Unknown command: " + cmd + " (type /help)")
    end
    _print_prompt()

  be on_agent_token(token: String) =>
    """
    Stream each incoming text delta directly to stdout in real time.
    """
    if not _streamed_any then
      if _one_shot_prompt is None then
        _env.out.print("")
      end
      _streamed_any = true
    end
    _env.out.write(token)

  be on_agent_approval_required(call: ToolCall) =>
    """
    In interactive mode, prompt `[y/N]` for mutating tools; in headless `-p` mode without `-y`, deny safely.
    """
    if _one_shot_prompt isnt None then
      match _agent
      | let a: CoderAgent =>
        a.deny_tool(call.id, "Headless one-shot mode requires --yes (-y) to execute mutating tools")
      end
      return
    end

    if _streamed_any then
      _env.out.print("")
      _streamed_any = false
    end
    _pending_approvals.push(call.id)
    if _pending_approvals.size() == 1 then
      _env.out.write("\n[approve?] " + call.name + "(" + call.arguments_json + ") [y/N]: ")
    end

  be on_agent_tool_call(call: ToolCall) =>
    """
    Display a tool invocation banner before execution.
    """
    if _streamed_any then
      _env.out.print("")
      _streamed_any = false
    end
    _env.out.print("\n[tool] " + call.name + "(" + call.arguments_json + ")")

  be on_agent_tool_result(result: ToolResult) =>
    """
    Display a summary badge when a tool finishes executing.
    """
    let status = if result.is_error then "error" else "ok" end
    _env.out.print("[result:" + status + "] " + result.tool_name + " (" + result.output.size().string() + " bytes)")

  be on_agent_response(text: String) =>
    """
    Finish the streamed response line and either exit with code 0 (one-shot) or show prompt (interactive).
    """
    _agent_busy = false
    if _streamed_any then
      _env.out.print("\n")
    else
      _env.out.print("\n" + text + "\n")
    end
    _streamed_any = false

    if _one_shot_prompt isnt None then
      _dispose_signals()
      _env.exitcode(0)
    else
      _print_prompt()
    end

  be on_agent_error(err: String) =>
    """
    Print an error message to stderr and either exit with code 1 (one-shot) or show prompt (interactive).
    """
    _agent_busy = false
    _streamed_any = false
    _pending_approvals.clear()
    _env.err.print("\n[error] " + err + "\n")

    if _one_shot_prompt isnt None then
      _dispose_signals()
      _env.exitcode(1)
    else
      _print_prompt()
    end

  fun _print_prompt() =>
    _env.out.write("> ")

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
