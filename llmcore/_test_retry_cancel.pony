use "collections"
use "net"
use "pony_test"

class \nodoc\ iso _TestLLMClientRetryBackoff is UnitTest
  fun name(): String => "LLMClient/retry_transient_429_backoff"

  fun apply(h: TestHelper) =>
    h.long_test(4_000_000_000)
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _MockFlaky429Server(listen_auth, connect_auth, h)

actor _MockFlaky429Server is TCPListenerActor
  var _tcp_listener: TCPListener = TCPListener.none()
  let _server_auth: TCPServerAuth
  let _connect_auth: TCPConnectAuth
  let _h: TestHelper
  var _attempts: USize = 0

  new create(
    listen_auth: TCPListenAuth,
    connect_auth: TCPConnectAuth,
    h: TestHelper)
  =>
    _server_auth = TCPServerAuth(listen_auth)
    _connect_auth = connect_auth
    _h = h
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
        .api_key("sk-retry-test")
        .model("gpt-5.4")
        .driver(OpenAIDriver)
        .resolve()?

      let receiver = _RetryTestReceiver(_h, this)
      let client = LLMClient(_connect_auth)
      client.complete(profile, "Hello after retry", receiver)
    else
      _h.fail("Failed to configure retry test")
      _tcp_listener.close()
      _h.complete(false)
    end

  fun ref _on_listen_failure() =>
    _h.fail("Failed to bind mock 429 server")
    _h.complete(false)

  fun ref _on_accept(fd: U32): TCPConnectionActor =>
    _attempts = _attempts + 1
    _MockFlaky429Conn(_server_auth, fd, _h, _attempts)

actor _MockFlaky429Conn is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _h: TestHelper
  let _attempt: USize
  var _req_buf: String iso = recover iso String end
  var _responded: Bool = false

  new create(server_auth: TCPServerAuth, fd: U32, h: TestHelper, attempt: USize) =>
    _h = h
    _attempt = attempt
    _tcp = TCPConnection.server(server_auth, fd, this, this)

  fun ref _connection(): TCPConnection =>
    _tcp

  fun ref _on_start_failure(reason: StartFailureReason) =>
    _h.fail("Flaky server connection failed")
    _h.complete(false)

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _req_buf.append(consume data)
    let snapshot: String val = _req_buf.clone()
    if (not _responded) and snapshot.contains("\r\n\r\n") then
      _responded = true
      if _attempt == 1 then
        let err_body = """{"error":{"message":"Rate limit exceeded"}}"""
        let resp: String =
          "HTTP/1.1 429 Too Many Requests\r\n" +
          "Content-Type: application/json\r\n" +
          "Content-Length: " + err_body.size().string() + "\r\n" +
          "Connection: close\r\n\r\n" +
          err_body
        _tcp.send(resp)
      else
        let ok_body = """{"choices":[{"message":{"role":"assistant","content":"Recovered on attempt 2"}}]}"""
        let resp: String =
          "HTTP/1.1 200 OK\r\n" +
          "Content-Type: application/json\r\n" +
          "Content-Length: " + ok_body.size().string() + "\r\n" +
          "Connection: close\r\n\r\n" +
          ok_body
        _tcp.send(resp)
      end
      _tcp.close()
    end
    KeepReading

actor _RetryTestReceiver is LLMResponseHandler
  let _h: TestHelper
  let _server: _MockFlaky429Server

  new create(h: TestHelper, server: _MockFlaky429Server) =>
    _h = h
    _server = server

  be on_llm_response(output: String) =>
    _h.assert_eq[String]("Recovered on attempt 2", output)
    _server.shutdown()
    _h.complete(true)

  be on_llm_error(err: String) =>
    _h.fail("Expected retry recovery, got error: " + err)
    _server.shutdown()
    _h.complete(false)

class \nodoc\ iso _TestLLMClientCancelToken is UnitTest
  fun name(): String => "LLMClient/cancel_token_aborts_request"

  fun apply(h: TestHelper) =>
    h.long_test(2_000_000_000)
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _MockSilentServer(listen_auth, connect_auth, h)

actor _MockSilentServer is TCPListenerActor
  var _tcp_listener: TCPListener = TCPListener.none()
  let _server_auth: TCPServerAuth
  let _connect_auth: TCPConnectAuth
  let _h: TestHelper

  new create(
    listen_auth: TCPListenAuth,
    connect_auth: TCPConnectAuth,
    h: TestHelper)
  =>
    _server_auth = TCPServerAuth(listen_auth)
    _connect_auth = connect_auth
    _h = h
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
        .api_key("sk-cancel")
        .model("gpt-5.4")
        .driver(OpenAIDriver)
        .resolve()?

      let tok = CancelToken
      let receiver = _CancelClientReceiver(_h, this)
      let client = LLMClient(_connect_auth)
      client.complete(profile, "Never responds", receiver, tok)
      tok.cancel()
    else
      _h.fail("Failed to configure cancel token test")
      _tcp_listener.close()
      _h.complete(false)
    end

  fun ref _on_listen_failure() =>
    _h.fail("Failed to bind silent server")
    _h.complete(false)

  fun ref _on_accept(fd: U32): TCPConnectionActor =>
    _SilentConn(_server_auth, fd)

actor _SilentConn is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()

  new create(server_auth: TCPServerAuth, fd: U32) =>
    _tcp = TCPConnection.server(server_auth, fd, this, this)

  fun ref _connection(): TCPConnection =>
    _tcp

  fun ref _on_start_failure(reason: StartFailureReason) =>
    None

actor _CancelClientReceiver is LLMResponseHandler
  let _h: TestHelper
  let _server: _MockSilentServer

  new create(h: TestHelper, server: _MockSilentServer) =>
    _h = h
    _server = server

  be on_llm_response(output: String) =>
    _h.fail("Expected cancellation error, not output: " + output)
    _server.shutdown()
    _h.complete(false)

  be on_llm_error(err: String) =>
    _h.assert_eq[String]("Request cancelled", err)
    _server.shutdown()
    _h.complete(true)
