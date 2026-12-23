use "collections"
use "net"
use "pony_test"

class \nodoc\ iso _TestLLMClientStreamRawChat is UnitTest
  fun name(): String => "LLMClient/stream_raw_chat_with_tools"

  fun apply(h: TestHelper) =>
    h.long_test(2_000_000_000)
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _MockStreamRawServer(listen_auth, connect_auth, h)

actor _MockStreamRawServer is TCPListenerActor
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
        .api_key("sk-stream-raw")
        .model("gpt-5.4")
        .driver(OpenAIDriver)
        .resolve()?

      let msgs_json = """[{"role":"user","content":"Check workspace"}]"""
      let tools_json = """[{"type":"function","function":{"name":"list_dir"}}]"""

      let receiver = _StreamRawTestReceiver(_h, this)
      let client = LLMClient(_connect_auth)
      client.stream_raw_chat(
        profile,
        msgs_json,
        tools_json,
        "You are PonyCoder.",
        receiver
      )
    else
      _h.fail("Failed to configure stream_raw_chat test")
      _tcp_listener.close()
      _h.complete(false)
    end

  fun ref _on_listen_failure() =>
    _h.fail("Failed to bind mock stream_raw_chat server")
    _h.complete(false)

  fun ref _on_accept(fd: U32): TCPConnectionActor =>
    _MockStreamRawServerConn(_server_auth, fd, _h)

actor _MockStreamRawServerConn is (TCPConnectionActor & ServerLifecycleEventReceiver)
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
    _h.fail("Mock stream_raw_chat connection failed")
    _h.complete(false)

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _req_buf.append(consume data)
    let snapshot: String val = _req_buf.clone()
    if (not _responded) and snapshot.contains("\r\n\r\n") then
      _responded = true
      _h.assert_true(snapshot.contains("\"stream\":true"))
      _h.assert_true(snapshot.contains("\"tools\""))

      let sse_body: String =
        "data: {\"choices\":[{\"delta\":{\"content\":\"Checking\"}}]}\n\n" +
        "data: {\"choices\":[{\"delta\":{\"content\":\" files...\"}}]}\n\n" +
        "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_9\",\"type\":\"function\",\"function\":{\"name\":\"list_dir\",\"arguments\":\"{\\\"path\\\":\"}}]}}]}\n\n" +
        "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\".\\\"}\"}}]}}]}\n\n" +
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

actor _StreamRawTestReceiver is LLMRawStreamHandler
  let _h: TestHelper
  let _server: _MockStreamRawServer
  let _tokens: Array[String] = Array[String]

  new create(h: TestHelper, server: _MockStreamRawServer) =>
    _h = h
    _server = server

  be on_llm_stream_token(token: String) =>
    _tokens.push(token)

  be on_llm_stream_complete(full_text: String, synthesized_raw_json: String) =>
    _h.assert_eq[USize](2, _tokens.size())
    _h.assert_eq[String]("Checking files...", full_text)
    _h.assert_true(synthesized_raw_json.contains("\"tool_calls\""))
    _h.assert_true(synthesized_raw_json.contains("call_9"))
    _h.assert_true(synthesized_raw_json.contains("list_dir"))
    _server.shutdown()
    _h.complete(true)

  be on_llm_error(err: String) =>
    _h.fail("Unexpected stream_raw_chat error: " + err)
    _server.shutdown()
    _h.complete(false)
