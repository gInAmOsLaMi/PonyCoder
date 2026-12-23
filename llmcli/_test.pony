use "collections"
use "files"
use "net"
use "pony_test"
use "llmcore"
use "llmtools"
use "llmagent"

actor \nodoc\ Main is TestList
  new create(env: Env) =>
    PonyTest(env, this)

  new make() =>
    None

  fun tag tests(test: PonyTest) =>
    test(_TestCLIArgParser)
    test(_TestCLICommandParser)
    test(_TestCLIConfigStore)
    test(_TestProjectContextLoader)
    test(_TestCoderCLIApprovalFlow)
    test(_TestCoderCLISigIntCancel)

class \nodoc\ iso _TestCLIArgParser is UnitTest
  fun name(): String => "CLIArgParser/one_shot_and_flags"

  fun apply(h: TestHelper) =>
    // 1. Default interactive invocation
    let o1 = CLIArgParser.parse(["PonyCoder"])
    h.assert_true(o1.one_shot_prompt is None)
    h.assert_false(o1.auto_approve)
    h.assert_eq[String](".", o1.workspace_dir)

    // 2. One-shot -p with -y and -C
    let o2 = CLIArgParser.parse(["PonyCoder"; "-p"; "fix tests"; "-y"; "-C"; "./sub"])
    match o2.one_shot_prompt
    | let p: String => h.assert_eq[String]("fix tests", p)
    else
      h.fail("Expected one-shot prompt")
    end
    h.assert_true(o2.auto_approve)
    h.assert_eq[String]("./sub", o2.workspace_dir)

    // 3. --prompt=<text> syntax
    let o3 = CLIArgParser.parse(["PonyCoder"; "--prompt=explain main.pony"])
    match o3.one_shot_prompt
    | let p: String => h.assert_eq[String]("explain main.pony", p)
    else
      h.fail("Expected --prompt= value")
    end

class \nodoc\ iso _TestCLICommandParser is UnitTest
  fun name(): String => "CLICommandParser/slash_commands_and_prompts"

  fun apply(h: TestHelper) =>
    // 1. Regular user prompt
    (let c1, let a1) = CLICommandParser.parse("  Write a Pony actor  \n")
    h.assert_eq[String]("prompt", c1)
    h.assert_eq[String]("Write a Pony actor", a1)

    // 2. Slash command without arguments
    (let c2, let a2) = CLICommandParser.parse("/status\r\n")
    h.assert_eq[String]("/status", c2)
    h.assert_eq[String]("", a2)

    // 3. Slash command with argument
    (let c3, let a3) = CLICommandParser.parse("  /model   gpt-5.4-mini  ")
    h.assert_eq[String]("/model", c3)
    h.assert_eq[String]("gpt-5.4-mini", a3)

    // 4. Toggle, save, reload, & cancel commands
    (let c4, let a4) = CLICommandParser.parse("/auto")
    h.assert_eq[String]("/auto", c4)
    h.assert_eq[String]("", a4)

    (let c5, let a5) = CLICommandParser.parse("/save global")
    h.assert_eq[String]("/save", c5)
    h.assert_eq[String]("global", a5)

    (let c6, let a6) = CLICommandParser.parse("/reload")
    h.assert_eq[String]("/reload", c6)
    h.assert_eq[String]("", a6)

    (let c7, let a7) = CLICommandParser.parse("/cancel")
    h.assert_eq[String]("/cancel", c7)
    h.assert_eq[String]("", a7)

class \nodoc\ iso _TestCLIConfigStore is UnitTest
  fun name(): String => "CLIConfigStore/save_and_precedence"

  fun apply(h: TestHelper) ? =>
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_cfg_test_")?

    try
      let home_dir = tmp_dir.join("home")?
      home_dir.mkdir()
      let ws_dir = tmp_dir.join("workspace")?
      ws_dir.mkdir()

      // 1. Save global ~/.ponycoder.json
      let global_fp = home_dir.join(".ponycoder.json")?
      h.assert_true(
        CLIConfigStore.save(
          global_fp,
          StoredCLIConfig("openai", "gpt-5.4", "https://openai.com", "sk-global", false)
        )
      )

      // 2. Save local ./.ponycoder.json overriding model + auto_approve
      let local_fp = ws_dir.join(".ponycoder.json")?
      h.assert_true(
        CLIConfigStore.save(
          local_fp,
          StoredCLIConfig("", "gpt-5.4-mini", "", "", true)
        )
      )

      let env_map = recover val
        let m = Map[String, String]
        m("HOME") = home_dir.path
        m
      end

      let loaded = CLIConfigStore.load(h.env.root, ws_dir, env_map)
      h.assert_eq[String]("openai", loaded.provider)
      h.assert_eq[String]("gpt-5.4-mini", loaded.model)
      h.assert_eq[String]("https://openai.com", loaded.base_url)
      h.assert_eq[String]("sk-global", loaded.api_key)
      h.assert_true(loaded.auto_approve)
    then
      tmp_dir.remove()
    end

class \nodoc\ iso _TestProjectContextLoader is UnitTest
  fun name(): String => "ProjectContextLoader/reads_ponycoder_md"

  fun apply(h: TestHelper) ? =>
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_ctx_test_")?

    try
      // 1. Without PONYCODER.md, returns base prompt unchanged
      let base = ProjectContextLoader.build_system_prompt(tmp_dir, "BASE")
      h.assert_eq[String]("BASE", base)

      // 2. With PONYCODER.md present, appends project instructions
      let md_fp = tmp_dir.join("PONYCODER.md")?
      match CreateFile(md_fp)
      | let f: File =>
        f.write("Always run `ponyc -Dopenssl_3` before finishing.\n")
        f.dispose()
      end

      let enriched = ProjectContextLoader.build_system_prompt(tmp_dir, "BASE")
      h.assert_true(enriched.contains("BASE"))
      h.assert_true(enriched.contains("## Project Instructions (PONYCODER.md)"))
      h.assert_true(enriched.contains("Always run `ponyc -Dopenssl_3` before finishing."))
    then
      tmp_dir.remove()
    end

class \nodoc\ iso _TestCoderCLIApprovalFlow is UnitTest
  fun name(): String => "CoderCLI/interactive_approval_flow"

  fun apply(h: TestHelper) ? =>
    h.long_test(2_000_000_000)
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_cli_test_")?
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _MockCLIServer(listen_auth, connect_auth, tmp_dir, h)

actor _MockCLIServer is TCPListenerActor
  var _tcp_listener: TCPListener = TCPListener.none()
  let _server_auth: TCPServerAuth
  let _connect_auth: TCPConnectAuth
  let _tmp_dir: FilePath
  let _h: TestHelper
  var _turn: USize = 0

  new create(
    listen_auth: TCPListenAuth,
    connect_auth: TCPConnectAuth,
    tmp_dir: FilePath,
    h: TestHelper)
  =>
    _server_auth = TCPServerAuth(listen_auth)
    _connect_auth = connect_auth
    _tmp_dir = tmp_dir
    _h = h
    _tcp_listener = TCPListener(listen_auth, "127.0.0.1", "0", this)

  be shutdown() =>
    _tcp_listener.close()
    _tmp_dir.remove()

  fun ref _listener(): TCPListener =>
    _tcp_listener

  fun ref _on_listening() =>
    try
      (_, let port) = _tcp_listener.local_address().name()?
      let profile = LLMConfig
        .base_url("http://127.0.0.1:" + port + "/v1")
        .api_key("sk-cli-test")
        .model("gpt-5.4")
        .driver(OpenAIDriver)
        .resolve()?

      let client = LLMClient(_connect_auth)
      let dir = _tmp_dir
      let registry = recover iso BuiltinCodingTools.register_all(ToolRegistry, dir) end
      let probe = _CLIApprovalProbe(_h, this, _tmp_dir)
      let agent = CoderAgent(client, profile, OpenAIProviderKind, consume registry, probe)
      probe.bind_agent(agent)
      agent.prompt("Create cli_ok.pony")
    else
      _h.fail("Failed to start CLI approval test")
      shutdown()
      _h.complete(false)
    end

  fun ref _on_listen_failure() =>
    _h.fail("Failed to bind mock CLI server")
    _h.complete(false)

  fun ref _on_accept(fd: U32): TCPConnectionActor =>
    _turn = _turn + 1
    _MockCLIServerConn(_server_auth, fd, _h, _turn)

actor _MockCLIServerConn is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _h: TestHelper
  let _turn: USize
  var _req_buf: String iso = recover iso String end
  var _responded: Bool = false

  new create(server_auth: TCPServerAuth, fd: U32, h: TestHelper, turn: USize) =>
    _h = h
    _turn = turn
    _tcp = TCPConnection.server(server_auth, fd, this, this)

  fun ref _connection(): TCPConnection =>
    _tcp

  fun ref _on_start_failure(reason: StartFailureReason) =>
    _h.fail("Mock CLI connection failed")
    _h.complete(false)

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _req_buf.append(consume data)
    let snapshot: String val = _req_buf.clone()
    if (not _responded) and snapshot.contains("\r\n\r\n") then
      _responded = true
      let sse_body: String =
        if _turn == 1 then
          "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_cli_1\",\"type\":\"function\",\"function\":{\"name\":\"write_file\",\"arguments\":\"{\\\"path\\\":\\\"cli_ok.pony\\\",\\\"content\\\":\\\"actor Main\\\\n\\\"}\"}}]}}]}\n\n" +
          "data: [DONE]\n\n"
        else
          _h.assert_true(snapshot.contains("call_cli_1"))
          "data: {\"choices\":[{\"delta\":{\"content\":\"CLI approved and wrote file.\"}}]}\n\n" +
          "data: [DONE]\n\n"
        end

      let http_resp: String =
        "HTTP/1.1 200 OK\r\n" +
        "Content-Type: text/event-stream\r\n" +
        "Content-Length: " + sse_body.size().string() + "\r\n" +
        "Connection: close\r\n\r\n" +
        sse_body

      _tcp.send(http_resp)
      _tcp.close()
    end
    KeepReading

actor _CLIApprovalProbe is AgentEventListener
  let _h: TestHelper
  let _server: _MockCLIServer
  let _tmp_dir: FilePath
  var _agent: (CoderAgent | None) = None
  var _approved: Bool = false

  new create(h: TestHelper, server: _MockCLIServer, tmp_dir: FilePath) =>
    _h = h
    _server = server
    _tmp_dir = tmp_dir

  be bind_agent(agent: CoderAgent) =>
    _agent = agent

  be on_agent_token(token: String) =>
    None

  be on_agent_approval_required(call: ToolCall) =>
    _approved = true
    _h.assert_eq[String]("write_file", call.name)
    match _agent
    | let a: CoderAgent => a.approve_tool(call.id)
    end

  be on_agent_tool_call(call: ToolCall) =>
    _h.assert_true(_approved)

  be on_agent_tool_result(result: ToolResult) =>
    _h.assert_false(result.is_error)

  be on_agent_response(text: String) =>
    _h.assert_eq[String]("CLI approved and wrote file.", text)
    try
      let fp = _tmp_dir.join("cli_ok.pony")?
      _h.assert_true(fp.exists())
    else
      _h.fail("Expected cli_ok.pony on disk")
    end
    _server.shutdown()
    _h.complete(true)

  be on_agent_error(err: String) =>
    _h.fail("Unexpected CLI error: " + err)
    _server.shutdown()
    _h.complete(false)

class \nodoc\ iso _TestCoderCLISigIntCancel is UnitTest
  fun name(): String => "CoderCLI/sigint_cancels_active_turn"

  fun apply(h: TestHelper) ? =>
    h.long_test(2_000_000_000)
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_cli_sigint_")?
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _MockCLISigIntServer(listen_auth, connect_auth, tmp_dir, h)

actor _MockCLISigIntServer is TCPListenerActor
  var _tcp_listener: TCPListener = TCPListener.none()
  let _server_auth: TCPServerAuth
  let _connect_auth: TCPConnectAuth
  let _tmp_dir: FilePath
  let _h: TestHelper

  new create(
    listen_auth: TCPListenAuth,
    connect_auth: TCPConnectAuth,
    tmp_dir: FilePath,
    h: TestHelper)
  =>
    _server_auth = TCPServerAuth(listen_auth)
    _connect_auth = connect_auth
    _tmp_dir = tmp_dir
    _h = h
    _tcp_listener = TCPListener(listen_auth, "127.0.0.1", "0", this)

  be shutdown() =>
    _tcp_listener.close()
    _tmp_dir.remove()

  fun ref _listener(): TCPListener =>
    _tcp_listener

  fun ref _on_listening() =>
    try
      (_, let port) = _tcp_listener.local_address().name()?
      let profile = LLMConfig
        .base_url("http://127.0.0.1:" + port + "/v1")
        .api_key("sk-sigint-test")
        .model("gpt-5.4")
        .driver(OpenAIDriver)
        .resolve()?

      let client = LLMClient(_connect_auth)
      let dir = _tmp_dir
      let registry = recover iso BuiltinCodingTools.register_all(ToolRegistry, dir) end
      let probe = _CLISigIntProbe(_h, this)
      let agent = CoderAgent(client, profile, OpenAIProviderKind, consume registry, probe)
      agent.prompt("Hang until Ctrl+C")
      agent.cancel()
    else
      _h.fail("Failed to start CLI SIGINT test")
      shutdown()
      _h.complete(false)
    end

  fun ref _on_listen_failure() =>
    _h.fail("Failed to bind mock SIGINT server")
    _h.complete(false)

  fun ref _on_accept(fd: U32): TCPConnectionActor =>
    _SilentCLIConn(_server_auth, fd)

actor _SilentCLIConn is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()

  new create(server_auth: TCPServerAuth, fd: U32) =>
    _tcp = TCPConnection.server(server_auth, fd, this, this)

  fun ref _connection(): TCPConnection =>
    _tcp

  fun ref _on_start_failure(reason: StartFailureReason) =>
    None

actor _CLISigIntProbe is AgentEventListener
  let _h: TestHelper
  let _server: _MockCLISigIntServer
  var _done: Bool = false

  new create(h: TestHelper, server: _MockCLISigIntServer) =>
    _h = h
    _server = server

  be on_agent_token(token: String) =>
    None

  be on_agent_approval_required(call: ToolCall) =>
    None

  be on_agent_tool_call(call: ToolCall) =>
    None

  be on_agent_tool_result(result: ToolResult) =>
    None

  be on_agent_response(text: String) =>
    if not _done then
      _done = true
      _h.fail("Expected SIGINT cancellation, not response")
      _server.shutdown()
      _h.complete(false)
    end

  be on_agent_error(err: String) =>
    if not _done then
      _done = true
      _h.assert_eq[String]("Cancelled by user", err)
      _server.shutdown()
      _h.complete(true)
    end
