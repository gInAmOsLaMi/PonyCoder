use "collections"
use "files"
use "json"
use "net"
use "pony_test"
use "llmcore"
use "llmtools"

actor \nodoc\ Main is TestList
  new create(env: Env) =>
    PonyTest(env, this)

  new make() =>
    None

  fun tag tests(test: PonyTest) =>
    test(_TestCoderAgentEndToEnd)
    test(_TestCoderAgentCancel)
    test(_TestCoderAgentTruncation)
    test(_TestCoderAgentApprovalDeny)
    test(_TestAgentScratchpad)
    test(_TestContextWindowCompactor)

class \nodoc\ iso _TestContextWindowCompactor is UnitTest
  fun name(): String => "ContextWindowCompactor/sliding_window_and_tool_pair_safety"

  fun apply(h: TestHelper) ? =>
    let conv = ToolConversation(OpenAIProviderKind)
      .add_user_message("Initial task: refactor all Pony actors")

    // Append 5 assistant tool_call + tool_result pairs (total = 11 messages)
    var i: USize = 0
    while i < 5 do
      let call_id: String = "call_" + i.string()
      let resp: String =
        "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"tool_calls\":[{\"id\":\"" +
        call_id +
        "\",\"type\":\"function\",\"function\":{\"name\":\"read_file\",\"arguments\":\"{\\\"path\\\":\\\"a.pony\\\"}\"}}]}}]}"
      h.assert_true(conv.record_assistant_tool_turn(resp))
      conv.add_tool_results([ToolResult(call_id, "read_file", "012345678901234567890123456789")])
      i = i + 1
    end

    let raw_json = conv.messages_json_string()

    // 1. When max_chars is larger than payload, payload is returned unchanged
    let untouched = _ContextWindowCompactor.compact(OpenAIProviderKind, raw_json, raw_json.size() + 100)
    h.assert_eq[String](raw_json, untouched)

    // 2. Compact with small threshold (300 chars) and keep_recent = 3.
    // Index `11 - 3 = 8` is a `tool` message, so cut_idx must step back to 7 (`assistant`)
    // leaving 6 messages: [user_0, compaction_notice, assistant_7, tool_8, assistant_9, tool_10].
    let compacted_json = _ContextWindowCompactor.compact(OpenAIProviderKind, raw_json, 300, 3)
    h.assert_true(compacted_json.size() < raw_json.size())

    match JSONParser.parse(compacted_json)
    | let arr: JSONArray =>
      h.assert_eq[USize](6, arr.size())
      let nav = JSONNav(arr)
      // Message 0: original first user message preserved
      h.assert_eq[String]("Initial task: refactor all Pony actors", nav(0)("content").as_string()?)
      // Message 1: compaction summary notice
      h.assert_true(nav(1)("content").as_string()?.contains("Context compacted:"))
      // Message 2: assistant tool_calls turn (not an orphaned tool message)
      h.assert_eq[String]("assistant", nav(2)("role").as_string()?)
      // Message 3: matching tool result turn
      h.assert_eq[String]("tool", nav(3)("role").as_string()?)
    else
      h.fail("Expected valid JSONArray after compaction")
    end

class \nodoc\ iso _TestCoderAgentEndToEnd is UnitTest
  fun name(): String => "CoderAgent/two_turn_streaming_tool_loop"

  fun apply(h: TestHelper) ? =>
    h.long_test(2_000_000_000)
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_agent_pkg_")?
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _MockAgentServer(listen_auth, connect_auth, tmp_dir, h)

actor _MockAgentServer is TCPListenerActor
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
        .api_key("sk-agent-test")
        .model("gpt-5.4")
        .driver(OpenAIDriver)
        .resolve()?

      let client = LLMClient(_connect_auth)
      let dir = _tmp_dir
      let registry = recover iso BuiltinCodingTools.register_all(ToolRegistry, dir) end
      let listener = _AgentTestListener(_h, this, _tmp_dir)
      let agent = CoderAgent(client, profile, OpenAIProviderKind, consume registry, listener)
      listener.bind_agent(agent)
      agent.prompt("Create hello.pony")
    else
      _h.fail("Failed to start CoderAgent test")
      shutdown()
      _h.complete(false)
    end

  fun ref _on_listen_failure() =>
    _h.fail("Failed to bind mock agent server")
    _h.complete(false)

  fun ref _on_accept(fd: U32): TCPConnectionActor =>
    _turn = _turn + 1
    _MockAgentServerConn(_server_auth, fd, _h, _turn)

actor _MockAgentServerConn is (TCPConnectionActor & ServerLifecycleEventReceiver)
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
    _h.fail("Mock agent connection failed")
    _h.complete(false)

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _req_buf.append(consume data)
    let snapshot: String val = _req_buf.clone()
    if (not _responded) and snapshot.contains("\r\n\r\n") then
      _responded = true
      let sse_body: String =
        if _turn == 1 then
          "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"write_file\",\"arguments\":\"{\\\"path\\\":\\\"hello.pony\\\",\"}}]}}]}\n\n" +
          "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\"content\\\":\\\"actor Main\\\\n\\\"}\"}}]}}]}\n\n" +
          "data: [DONE]\n\n"
        else
          _h.assert_true(snapshot.contains("\"role\":\"tool\""))
          _h.assert_true(snapshot.contains("call_1"))
          "data: {\"choices\":[{\"delta\":{\"content\":\"Created hello.pony\"}}]}\n\n" +
          "data: {\"choices\":[{\"delta\":{\"content\":\" successfully!\"}}]}\n\n" +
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

actor _AgentTestListener is AgentEventListener
  let _h: TestHelper
  let _server: _MockAgentServer
  let _tmp_dir: FilePath
  var _agent: (CoderAgent | None) = None
  var _saw_approval: Bool = false
  var _saw_call: Bool = false
  var _saw_result: Bool = false
  var _streamed: String iso = recover iso String end

  new create(h: TestHelper, server: _MockAgentServer, tmp_dir: FilePath) =>
    _h = h
    _server = server
    _tmp_dir = tmp_dir

  be bind_agent(agent: CoderAgent) =>
    _agent = agent

  be on_agent_token(token: String) =>
    _streamed.append(token)

  be on_agent_approval_required(call: ToolCall) =>
    _saw_approval = true
    _h.assert_eq[String]("write_file", call.name)
    match _agent
    | let a: CoderAgent => a.approve_tool(call.id)
    end

  be on_agent_tool_call(call: ToolCall) =>
    _saw_call = true
    _h.assert_eq[String]("write_file", call.name)

  be on_agent_tool_result(result: ToolResult) =>
    _saw_result = true
    _h.assert_false(result.is_error)

  be on_agent_response(text: String) =>
    _h.assert_true(_saw_approval)
    _h.assert_true(_saw_call)
    _h.assert_true(_saw_result)
    let streamed_str: String val = _streamed = recover iso String end
    _h.assert_eq[String]("Created hello.pony successfully!", streamed_str)
    _h.assert_eq[String]("Created hello.pony successfully!", text)
    try
      let fp = _tmp_dir.join("hello.pony")?
      _h.assert_true(fp.exists())
    else
      _h.fail("Expected hello.pony on disk")
    end
    _server.shutdown()
    _h.complete(true)

  be on_agent_error(err: String) =>
    _h.fail("Unexpected agent error: " + err)
    _server.shutdown()
    _h.complete(false)

class \nodoc\ iso _TestCoderAgentCancel is UnitTest
  fun name(): String => "CoderAgent/cancel_in_flight_turn"

  fun apply(h: TestHelper) ? =>
    h.long_test(2_000_000_000)
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_agent_cancel_")?
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _HangingAgentServer(listen_auth, connect_auth, tmp_dir, h)

actor _HangingAgentServer is TCPListenerActor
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
        .api_key("sk-cancel-test")
        .model("gpt-5.4")
        .driver(OpenAIDriver)
        .resolve()?

      let client = LLMClient(_connect_auth)
      let dir = _tmp_dir
      let registry = recover iso BuiltinCodingTools.register_all(ToolRegistry, dir) end
      let listener = _CancelTestListener(_h, this)
      let agent = CoderAgent(client, profile, OpenAIProviderKind, consume registry, listener)
      agent.prompt("Hang forever")
      agent.cancel()
    else
      _h.fail("Failed to start cancel test")
      shutdown()
      _h.complete(false)
    end

  fun ref _on_listen_failure() =>
    _h.fail("Failed to bind hanging server")
    _h.complete(false)

  fun ref _on_accept(fd: U32): TCPConnectionActor =>
    _HangingServerConn(_server_auth, fd, _h)

actor _HangingServerConn is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _h: TestHelper

  new create(server_auth: TCPServerAuth, fd: U32, h: TestHelper) =>
    _h = h
    _tcp = TCPConnection.server(server_auth, fd, this, this)

  fun ref _connection(): TCPConnection =>
    _tcp

  fun ref _on_start_failure(reason: StartFailureReason) =>
    None

actor _CancelTestListener is AgentEventListener
  let _h: TestHelper
  let _server: _HangingAgentServer
  var _done: Bool = false

  new create(h: TestHelper, server: _HangingAgentServer) =>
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
      _h.fail("Expected cancellation error, not response")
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

class \nodoc\ iso _TestCoderAgentTruncation is UnitTest
  fun name(): String => "CoderAgent/truncation_warning"

  fun apply(h: TestHelper) ? =>
    h.long_test(2_000_000_000)
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_agent_trunc_")?
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _TruncatedAgentServer(listen_auth, connect_auth, tmp_dir, h)

actor _TruncatedAgentServer is TCPListenerActor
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
        .api_key("sk-trunc-test")
        .model("gpt-5.4")
        .driver(OpenAIDriver)
        .resolve()?

      let client = LLMClient(_connect_auth)
      let dir = _tmp_dir
      let registry = recover iso BuiltinCodingTools.register_all(ToolRegistry, dir) end
      let listener = _TruncationTestListener(_h, this)
      let agent = CoderAgent(client, profile, OpenAIProviderKind, consume registry, listener)
      agent.prompt("Write a huge file")
    else
      _h.fail("Failed to start truncation test")
      shutdown()
      _h.complete(false)
    end

  fun ref _on_listen_failure() =>
    _h.fail("Failed to bind truncation server")
    _h.complete(false)

  fun ref _on_accept(fd: U32): TCPConnectionActor =>
    _TruncatedServerConn(_server_auth, fd)

actor _TruncatedServerConn is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  var _req_buf: String iso = recover iso String end
  var _responded: Bool = false

  new create(server_auth: TCPServerAuth, fd: U32) =>
    _tcp = TCPConnection.server(server_auth, fd, this, this)

  fun ref _connection(): TCPConnection =>
    _tcp

  fun ref _on_start_failure(reason: StartFailureReason) =>
    None

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _req_buf.append(consume data)
    let snapshot: String val = _req_buf.clone()
    if (not _responded) and snapshot.contains("\r\n\r\n") then
      _responded = true
      let sse_body: String =
        "data: {\"choices\":[{\"delta\":{\"content\":\"Cut off mid-sentence\"}}]}\n\n" +
        "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"length\"}],\"usage\":{\"prompt_tokens\":100,\"completion_tokens\":4096,\"total_tokens\":4196}}\n\n" +
        "data: [DONE]\n\n"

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

actor _TruncationTestListener is AgentEventListener
  let _h: TestHelper
  let _server: _TruncatedAgentServer

  new create(h: TestHelper, server: _TruncatedAgentServer) =>
    _h = h
    _server = server

  be on_agent_token(token: String) =>
    None

  be on_agent_approval_required(call: ToolCall) =>
    None

  be on_agent_tool_call(call: ToolCall) =>
    _h.fail("Did not expect tool call")

  be on_agent_tool_result(result: ToolResult) =>
    None

  be on_agent_response(text: String) =>
    _h.assert_true(text.contains("Cut off mid-sentence"))
    _h.assert_true(text.contains("[Warning: response truncated at max token limit]"))
    _server.shutdown()
    _h.complete(true)

  be on_agent_error(err: String) =>
    _h.fail("Expected truncated warning response, got error: " + err)
    _server.shutdown()
    _h.complete(false)

class \nodoc\ iso _TestCoderAgentApprovalDeny is UnitTest
  fun name(): String => "CoderAgent/deny_destructive_tool"

  fun apply(h: TestHelper) ? =>
    h.long_test(2_000_000_000)
    let file_auth = FileAuth(h.env.root)
    let tmp_dir = FilePath.mkdtemp(file_auth, "ponycoder_agent_deny_")?
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _DenyMockServer(listen_auth, connect_auth, tmp_dir, h)

actor _DenyMockServer is TCPListenerActor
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
        .api_key("sk-deny-test")
        .model("gpt-5.4")
        .driver(OpenAIDriver)
        .resolve()?

      let client = LLMClient(_connect_auth)
      let dir = _tmp_dir
      let registry = recover iso BuiltinCodingTools.register_all(ToolRegistry, dir) end
      let listener = _DenyTestListener(_h, this, _tmp_dir)
      let agent = CoderAgent(client, profile, OpenAIProviderKind, consume registry, listener)
      listener.bind_agent(agent)
      agent.prompt("Delete everything")
    else
      _h.fail("Failed to start deny test")
      shutdown()
      _h.complete(false)
    end

  fun ref _on_listen_failure() =>
    _h.fail("Failed to bind deny server")
    _h.complete(false)

  fun ref _on_accept(fd: U32): TCPConnectionActor =>
    _turn = _turn + 1
    _DenyServerConn(_server_auth, fd, _h, _turn)

actor _DenyServerConn is (TCPConnectionActor & ServerLifecycleEventReceiver)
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
    None

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _req_buf.append(consume data)
    let snapshot: String val = _req_buf.clone()
    if (not _responded) and snapshot.contains("\r\n\r\n") then
      _responded = true
      let sse_body: String =
        if _turn == 1 then
          "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_deny_1\",\"type\":\"function\",\"function\":{\"name\":\"write_file\",\"arguments\":\"{\\\"path\\\":\\\"blocked.pony\\\",\\\"content\\\":\\\"bad\\\"}\"}}]}}]}\n\n" +
          "data: [DONE]\n\n"
        else
          _h.assert_true(snapshot.contains("User denied tool execution"))
          "data: {\"choices\":[{\"delta\":{\"content\":\"Understood, I did not write blocked.pony.\"}}]}\n\n" +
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

actor _DenyTestListener is AgentEventListener
  let _h: TestHelper
  let _server: _DenyMockServer
  let _tmp_dir: FilePath
  var _agent: (CoderAgent | None) = None

  new create(h: TestHelper, server: _DenyMockServer, tmp_dir: FilePath) =>
    _h = h
    _server = server
    _tmp_dir = tmp_dir

  be bind_agent(agent: CoderAgent) =>
    _agent = agent

  be on_agent_token(token: String) =>
    None

  be on_agent_approval_required(call: ToolCall) =>
    match _agent
    | let a: CoderAgent => a.deny_tool(call.id)
    end

  be on_agent_tool_call(call: ToolCall) =>
    _h.fail("Tool should not execute when denied")

  be on_agent_tool_result(result: ToolResult) =>
    _h.assert_true(result.is_error)
    _h.assert_eq[String]("User denied tool execution", result.output)

  be on_agent_response(text: String) =>
    _h.assert_eq[String]("Understood, I did not write blocked.pony.", text)
    try
      let fp = _tmp_dir.join("blocked.pony")?
      _h.assert_false(fp.exists())
    end
    _server.shutdown()
    _h.complete(true)

  be on_agent_error(err: String) =>
    _h.fail("Unexpected error: " + err)
    _server.shutdown()
    _h.complete(false)
