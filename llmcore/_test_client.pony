use "net"
use "pony_test"

class \nodoc\ iso _TestLLMClientEndToEnd is UnitTest
  fun name(): String => "LLMClient/end_to_end_http_post"

  fun apply(h: TestHelper) =>
    h.long_test(2_000_000_000)
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _MockLLMServer(listen_auth, connect_auth, h, 200)

class \nodoc\ iso _TestLLMClientHTTPError is UnitTest
  fun name(): String => "LLMClient/http_error_status"

  fun apply(h: TestHelper) =>
    h.long_test(2_000_000_000)
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _MockLLMServer(listen_auth, connect_auth, h, 401)

class \nodoc\ iso _TestLLMClientConnectionRefused is UnitTest
  fun name(): String => "LLMClient/connection_refused"

  fun apply(h: TestHelper) =>
    h.long_test(2_000_000_000)
    let connect_auth = TCPConnectAuth(h.env.root)
    try
      let profile = LLMConfig
        .base_url("http://127.0.0.1:59999")
        .api_key("sk-local-test")
        .model("gpt-5.4-mini")
        .driver(OpenAIDriver)
        .resolve()?

      let receiver = _TestErrorReceiver(h, "127.0.0.1")
      let client = LLMClient(connect_auth)
      client.complete(profile, "Ping", receiver)
    else
      h.fail("Invalid LLMConfig")
      h.complete(false)
    end

actor _MockLLMServer is TCPListenerActor
  var _tcp_listener: TCPListener = TCPListener.none()
  let _server_auth: TCPServerAuth
  let _connect_auth: TCPConnectAuth
  let _h: TestHelper
  let _status_code: U16

  new create(
    listen_auth: TCPListenAuth,
    connect_auth: TCPConnectAuth,
    h: TestHelper,
    status_code: U16)
  =>
    _server_auth = TCPServerAuth(listen_auth)
    _connect_auth = connect_auth
    _h = h
    _status_code = status_code
    _tcp_listener = TCPListener(listen_auth, "127.0.0.1", "0", this)

  be shutdown() =>
    _tcp_listener.close()

  fun ref _listener(): TCPListener =>
    _tcp_listener

  fun ref _on_listening() =>
    try
      (_, let port) = _tcp_listener.local_address().name()?
      let profile = LLMConfig
        .base_url("http://127.0.0.1:" + port + "/v1")
        .api_key("sk-local-test")
        .model("gpt-5.4-mini")
        .driver(OpenAIDriver)
        .resolve()?

      let receiver: LLMResponseHandler =
        if _status_code == 200 then
          _TestResponseReceiver(_h, this)
        else
          _TestErrorReceiver(_h, "HTTP " + _status_code.string(), this)
        end

      let client = LLMClient(_connect_auth)
      client.complete(profile, "Ping from Pony", receiver)
    else
      _h.fail("Failed to resolve local server port or LLMConfig")
      _tcp_listener.close()
      _h.complete(false)
    end

  fun ref _on_listen_failure() =>
    _h.fail("Failed to bind mock HTTP server on 127.0.0.1")
    _h.complete(false)

  fun ref _on_accept(fd: U32): TCPConnectionActor =>
    _MockLLMServerConn(_server_auth, fd, _h, _status_code)

actor _MockLLMServerConn is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _h: TestHelper
  let _status_code: U16
  var _req_buf: String iso = recover iso String end
  var _responded: Bool = false

  new create(
    server_auth: TCPServerAuth,
    fd: U32,
    h: TestHelper,
    status_code: U16)
  =>
    _h = h
    _status_code = status_code
    _tcp = TCPConnection.server(server_auth, fd, this, this)

  fun ref _connection(): TCPConnection =>
    _tcp

  fun ref _on_start_failure(reason: StartFailureReason) =>
    _h.fail("Mock server connection failed to start")
    _h.complete(false)

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _req_buf.append(consume data)
    let snapshot: String val = _req_buf.clone()
    if (not _responded) and snapshot.contains("\r\n\r\n") then
      _responded = true
      _h.assert_true(snapshot.contains("POST /v1/chat/completions HTTP/1.1"))
      _h.assert_true(snapshot.contains("Authorization: Bearer sk-local-test"))
      _h.assert_true(snapshot.contains("Ping from Pony"))

      (let status_line, let json_body) =
        if _status_code == 200 then
          (
            "HTTP/1.1 200 OK\r\n",
            """{"choices":[{"message":{"role":"assistant","content":"Pong from mock server!"}}]}"""
          )
        else
          (
            "HTTP/1.1 401 Unauthorized\r\n",
            """{"error":{"message":"Invalid API key"}}"""
          )
        end

      let http_resp: String =
        status_line +
        "Content-Type: application/json\r\n" +
        "Content-Length: " + json_body.size().string() + "\r\n" +
        "Connection: close\r\n\r\n" +
        json_body

      _tcp.send(http_resp)
      _tcp.close()
    end
    KeepReading

actor _TestResponseReceiver is LLMResponseHandler
  let _h: TestHelper
  let _server: _MockLLMServer

  new create(h: TestHelper, server: _MockLLMServer) =>
    _h = h
    _server = server

  be on_llm_response(output: String) =>
    _h.assert_eq[String]("Pong from mock server!", output)
    _server.shutdown()
    _h.complete(true)

  be on_llm_error(err: String) =>
    _h.fail("Unexpected LLM error: " + err)
    _server.shutdown()
    _h.complete(false)

actor _TestErrorReceiver is LLMResponseHandler
  let _h: TestHelper
  let _expected_substr: String
  let _server: (_MockLLMServer | None)

  new create(
    h: TestHelper,
    expected_substr: String,
    server: (_MockLLMServer | None) = None)
  =>
    _h = h
    _expected_substr = expected_substr
    _server = server

  be on_llm_response(output: String) =>
    _h.fail("Expected error, got response: " + output)
    match _server
    | let s: _MockLLMServer => s.shutdown()
    end
    _h.complete(false)

  be on_llm_error(err: String) =>
    _h.assert_true(err.contains(_expected_substr))
    match _server
    | let s: _MockLLMServer => s.shutdown()
    end
    _h.complete(true)
