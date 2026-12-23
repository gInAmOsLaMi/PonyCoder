use "collections"
use "net"
use "pony_test"

class \nodoc\ iso _TestLLMClientSSEStream is UnitTest
  fun name(): String => "LLMClient/sse_streaming"

  fun apply(h: TestHelper) =>
    h.long_test(2_000_000_000)
    let listen_auth = TCPListenAuth(h.env.root)
    let connect_auth = TCPConnectAuth(h.env.root)
    _MockSSEServer(listen_auth, connect_auth, h)

class \nodoc\ iso _TestDriversStreamParsing is UnitTest
  fun name(): String => "StreamingDrivers/delta_parsing"

  fun apply(h: TestHelper) =>
    // Anthropic content_block_delta vs non-text events
    h.assert_eq[String](
      "Hi",
      AnthropicDriver.extract_stream_delta(
        """{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}"""
      )
    )
    h.assert_eq[String](
      "",
      AnthropicDriver.extract_stream_delta("""{"type":"ping"}""")
    )

    // Gemini SSE endpoint and delta
    h.assert_eq[String](
      "https://googleapis.com" + "/models/gemini-2.5-flash:streamGenerateContent?alt=sse",
      GeminiDriver.stream_endpoint("https://googleapis.com", "gemini-2.5-flash")
    )
    h.assert_eq[String](
      "Gem",
      GeminiDriver.extract_stream_delta(
        """{"candidates":[{"content":{"parts":[{"text":"Gem"}]}}]}"""
      )
    )

    // Ollama NDJSON line
    h.assert_eq[String](
      "Local",
      OllamaDriver.extract_stream_delta(
        """{"model":"llama3.3","message":{"role":"assistant","content":"Local"},"done":false}"""
      )
    )

actor _MockSSEServer is TCPListenerActor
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
        .api_key("sk-stream-test")
        .model("gpt-5.4-mini")
        .driver(OpenAIDriver)
        .resolve()?

      let receiver = _TestStreamReceiver(_h, this)
      let client = LLMClient(_connect_auth)
      client.stream(profile, "Stream test", receiver)
    else
      _h.fail("Failed to configure streaming test")
      _tcp_listener.close()
      _h.complete(false)
    end

  fun ref _on_listen_failure() =>
    _h.fail("Failed to bind mock SSE server")
    _h.complete(false)

  fun ref _on_accept(fd: U32): TCPConnectionActor =>
    _MockSSEServerConn(_server_auth, fd, _h)

actor _MockSSEServerConn is (TCPConnectionActor & ServerLifecycleEventReceiver)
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
    _h.fail("Mock SSE server connection failed to start")
    _h.complete(false)

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    _req_buf.append(consume data)
    let snapshot: String val = _req_buf.clone()
    if (not _responded) and snapshot.contains("\r\n\r\n") then
      _responded = true
      _h.assert_true(snapshot.contains("\"stream\":true"))

      let sse_body: String =
        "data: {\"choices\":[{\"delta\":{\"content\":\"Hello\"}}]}\n\n" +
        "data: {\"choices\":[{\"delta\":{\"content\":\" streaming\"}}]}\n\n" +
        "data: {\"choices\":[{\"delta\":{\"content\":\" Pony!\"}}]}\n\n" +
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

actor _TestStreamReceiver is LLMStreamHandler
  let _h: TestHelper
  let _server: _MockSSEServer
  let _tokens: Array[String] = Array[String]

  new create(h: TestHelper, server: _MockSSEServer) =>
    _h = h
    _server = server

  be on_llm_token(token: String) =>
    _tokens.push(token)

  be on_llm_done(full_output: String) =>
    _h.assert_eq[USize](3, _tokens.size())
    try
      _h.assert_eq[String]("Hello", _tokens(0)?)
      _h.assert_eq[String](" streaming", _tokens(1)?)
      _h.assert_eq[String](" Pony!", _tokens(2)?)
    else
      _h.fail("Missing expected streamed tokens")
    end
    _h.assert_eq[String]("Hello streaming Pony!", full_output)
    _server.shutdown()
    _h.complete(true)

  be on_llm_error(err: String) =>
    _h.fail("Unexpected SSE error: " + err)
    _server.shutdown()
    _h.complete(false)
