use "json"
use "net"
use "pony_test"

class \nodoc\ iso _TestLLMClientRawChatTools is UnitTest
  fun name(): String => "LLMClient/complete_raw_chat_with_tools"

  fun apply(h: TestHelper) =>
    h.long_test(2_000_000_000)
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _MockRawToolServer(listen_auth, connect_auth, h)

actor _MockRawToolServer is TCPListenerActor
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
        .api_key("sk-raw-test")
        .model("gpt-5.4")
        .driver(OpenAIDriver)
        .resolve()?

      let msgs_json = """[{"role":"user","content":"Read main.pony"}]"""
      let tools_json = """[{"type":"function","function":{"name":"read_file"}}]"""

      let receiver = _RawChatTestReceiver(_h, this)
      let client = LLMClient(_connect_auth)
      client.complete_raw_chat(
        profile,
        msgs_json,
        tools_json,
        "You are PonyCoder.",
        receiver
      )
    else
      _h.fail("Failed to configure raw chat test")
      _tcp_listener.close()
      _h.complete(false)
    end

  fun ref _on_listen_failure() =>
    _h.fail("Failed to bind mock raw chat server")
    _h.complete(false)

  fun ref _on_accept(fd: U32): TCPConnectionActor =>
    _MockRawToolServerConn(_server_auth, fd, _h)

actor _MockRawToolServerConn is (TCPConnectionActor & ServerLifecycleEventReceiver)
  var _tcp: TCPConnection = TCPConnection.none()
  let _h: TestHelper
  var _req_buf: String iso = recover iso String end
  var _responded: Bool = false

  new create(server_auth: TCPServerAuth, fd: U32, h: TestHelper) =>
    _h = h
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
      _h.assert_true(snapshot.contains("\"tools\""))
      _h.assert_true(snapshot.contains("\"read_file\""))
      _h.assert_true(snapshot.contains("You are PonyCoder."))

      let json_body =
        """{"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"call_1","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"main.pony\"}"}}]}}]}"""

      let http_resp: String =
        "HTTP/1.1 200 OK\r\n" +
        "Content-Type: application/json\r\n" +
        "Content-Length: " + json_body.size().string() + "\r\n" +
        "Connection: close\r\n\r\n" +
        json_body

      _tcp.send(http_resp)
      _tcp.close()
    end
    KeepReading

actor _RawChatTestReceiver is LLMRawResponseHandler
  let _h: TestHelper
  let _server: _MockRawToolServer

  new create(h: TestHelper, server: _MockRawToolServer) =>
    _h = h
    _server = server

  be on_llm_raw_response(raw_json: String) =>
    _h.assert_true(raw_json.contains("\"tool_calls\""))
    _h.assert_true(raw_json.contains("call_1"))
    _server.shutdown()
    _h.complete(true)

  be on_llm_error(err: String) =>
    _h.fail("Unexpected raw chat error: " + err)
    _server.shutdown()
    _h.complete(false)
