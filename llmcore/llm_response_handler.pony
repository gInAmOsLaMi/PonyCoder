use "collections"
use "files"
use "json"
use "net"

interface tag LLMResponseHandler
  """
  Callback receiver notified asynchronously when an LLM HTTP request finishes or fails.
  """
  be on_llm_response(output: String)
    """
    Called with the extracted assistant text upon a successful 2xx HTTP response.
    """

  be on_llm_error(err: String)
    """
    Called with a diagnostic message if the network request fails or returns a non-2xx status.
    """

interface tag LLMStreamHandler
  """
  Callback receiver notified incrementally as streaming LLM tokens arrive.
  """
  be on_llm_token(token: String)
    """
    Called for each non-empty text delta extracted from the stream.
    """

  be on_llm_done(full_output: String)
    """
    Called once when the stream closes cleanly with the full accumulated response.
    """

  be on_llm_error(err: String)
    """
    Called if the connection fails, returns non-2xx HTTP status, or aborts unexpectedly.
    """

interface tag LLMRawResponseHandler
  """
  Callback receiver notified with the unparsed JSON body from an LLM endpoint.
  """
  be on_llm_raw_response(raw_json: String)
    """
    Called with the raw response body upon a 2xx HTTP status.
    """

  be on_llm_error(err: String)
    """
    Called if the network request fails or returns non-2xx HTTP status.
    """

interface tag LLMRawStreamHandler
  """
  Callback receiver notified with live text deltas AND the assembled JSON response (including streamed tool calls).
  """
  be on_llm_stream_token(token: String)
    """
    Called incrementally as text deltas arrive from the stream.
    """

  be on_llm_stream_complete(full_text: String, synthesized_raw_json: String)
    """
    Called once when the stream closes with both the accumulated text and normalized JSON response.
    """

  be on_llm_error(err: String)
    """
    Called if the connection fails, returns non-2xx HTTP status, or aborts unexpectedly.
    """

actor LLMClient
  """
  Zero-dependency HTTP/HTTPS execution actor using Pony's modern stdlib `net` package.
  """
  let _auth: TCPConnectAuth
  let _sslctx: (SSLContext val | None)

  new create(auth: TCPConnectAuth, ca_file: (FilePath | None) = None) =>
    """
    Initialize the client with network authority and an optional system CA certificate bundle.
    """
    _auth = auth
    _sslctx =
      try
        recover val
          let ctx = SSLContext
          match ca_file
          | let ca: FilePath =>
            ctx.set_authority(ca)?
          end
          ctx.set_client_verify(ca_file isnt None)
          ctx
        end
      else
        None
      end

  be complete(
    profile: RuntimeProfile,
    input: String,
    handler: LLMResponseHandler,
    cancel: (CancelToken | None) = None)
  =>
    """
    Execute a single-turn completion request against `profile` and report the result to `handler`.
    """
    let raw_url = profile.driver.endpoint(profile.base_url, profile.model)
    (let is_tls, let host, let port, let path) =
      try
        _URLParser.parse(raw_url)?
      else
        handler.on_llm_error("Invalid endpoint URL: " + raw_url)
        return
      end

    let body = profile.driver.payload(profile.model, input)
    let hdrs = profile.driver.headers(profile.api_key)
    let raw_request = _HTTPFormatter.build_post(host, path, hdrs, body)

    if is_tls then
      match _sslctx
      | let ctx: SSLContext val =>
        _LLMHTTPWorker.ssl(_auth, ctx, host, port, raw_request, profile.driver, handler, cancel)
      else
        handler.on_llm_error("SSLContext unavailable for HTTPS request")
      end
    else
      _LLMHTTPWorker.plain(_auth, host, port, raw_request, profile.driver, handler, cancel)
    end

  be stream(
    profile: RuntimeProfile,
    input: String,
    handler: LLMStreamHandler,
    cancel: (CancelToken | None) = None)
  =>
    """
    Execute a streaming completion request if `profile.driver` implements `StreamingDriver`.
    """
    let sdriver =
      match profile.driver
      | let sd: StreamingDriver => sd
      else
        handler.on_llm_error("Configured driver does not support streaming")
        return
      end

    let raw_url = sdriver.stream_endpoint(profile.base_url, profile.model)
    (let is_tls, let host, let port, let path) =
      try
        _URLParser.parse(raw_url)?
      else
        handler.on_llm_error("Invalid streaming endpoint URL: " + raw_url)
        return
      end

    let body = sdriver.stream_payload(profile.model, input)
    let hdrs = sdriver.headers(profile.api_key)
    let raw_request = _HTTPFormatter.build_post(host, path, hdrs, body)

    if is_tls then
      match _sslctx
      | let ctx: SSLContext val =>
        _LLMStreamWorker.ssl(_auth, ctx, host, port, raw_request, sdriver, handler, cancel)
      else
        handler.on_llm_error("SSLContext unavailable for HTTPS stream")
      end
    else
      _LLMStreamWorker.plain(_auth, host, port, raw_request, sdriver, handler, cancel)
    end

  be complete_chat(
    profile: RuntimeProfile,
    messages: Array[ChatMessage] val,
    handler: LLMResponseHandler,
    cancel: (CancelToken | None) = None)
  =>
    """
    Execute a multi-turn completion request against `profile` using a `ChatDriver`.
    """
    let cdriver =
      match profile.driver
      | let cd: ChatDriver => cd
      else
        handler.on_llm_error("Configured driver does not support multi-turn chat")
        return
      end

    let raw_url = cdriver.endpoint(profile.base_url, profile.model)
    (let is_tls, let host, let port, let path) =
      try
        _URLParser.parse(raw_url)?
      else
        handler.on_llm_error("Invalid endpoint URL: " + raw_url)
        return
      end

    let body = cdriver.chat_payload(profile.model, messages)
    let hdrs = cdriver.headers(profile.api_key)
    let raw_request = _HTTPFormatter.build_post(host, path, hdrs, body)

    if is_tls then
      match _sslctx
      | let ctx: SSLContext val =>
        _LLMHTTPWorker.ssl(_auth, ctx, host, port, raw_request, cdriver, handler, cancel)
      else
        handler.on_llm_error("SSLContext unavailable for HTTPS request")
      end
    else
      _LLMHTTPWorker.plain(_auth, host, port, raw_request, cdriver, handler, cancel)
    end

  be stream_chat(
    profile: RuntimeProfile,
    messages: Array[ChatMessage] val,
    handler: LLMStreamHandler,
    cancel: (CancelToken | None) = None)
  =>
    """
    Execute a multi-turn streaming completion request against `profile` using a `ChatDriver`.
    """
    let cdriver =
      match profile.driver
      | let cd: ChatDriver => cd
      else
        handler.on_llm_error("Configured driver does not support multi-turn streaming chat")
        return
      end

    let raw_url = cdriver.stream_endpoint(profile.base_url, profile.model)
    (let is_tls, let host, let port, let path) =
      try
        _URLParser.parse(raw_url)?
      else
        handler.on_llm_error("Invalid streaming endpoint URL: " + raw_url)
        return
      end

    let body = cdriver.chat_stream_payload(profile.model, messages)
    let hdrs = cdriver.headers(profile.api_key)
    let raw_request = _HTTPFormatter.build_post(host, path, hdrs, body)

    if is_tls then
      match _sslctx
      | let ctx: SSLContext val =>
        _LLMStreamWorker.ssl(_auth, ctx, host, port, raw_request, cdriver, handler, cancel)
      else
        handler.on_llm_error("SSLContext unavailable for HTTPS stream")
      end
    else
      _LLMStreamWorker.plain(_auth, host, port, raw_request, cdriver, handler, cancel)
    end

  be complete_raw_chat(
    profile: RuntimeProfile,
    messages_json: String,
    tools_json: (String | None),
    system_prompt: (String | None),
    handler: LLMRawResponseHandler,
    cancel: (CancelToken | None) = None)
  =>
    """
    Execute a tool-capable multi-turn request and deliver the raw JSON response to `handler`.
    """
    let tdriver =
      match profile.driver
      | let td: ToolCapableDriver => td
      else
        handler.on_llm_error("Configured driver does not support tool calling")
        return
      end

    let msgs_arr =
      match JSONParser.parse(messages_json)
      | let arr: JSONArray => arr
      else
        handler.on_llm_error("Invalid messages JSON array")
        return
      end

    let tools_arr: (JSONArray | None) =
      match tools_json
      | let tj: String =>
        match JSONParser.parse(tj)
        | let arr: JSONArray => arr
        else
          handler.on_llm_error("Invalid tools JSON array")
          return
        end
      else
        None
      end

    let raw_url = tdriver.endpoint(profile.base_url, profile.model)
    (let is_tls, let host, let port, let path) =
      try
        _URLParser.parse(raw_url)?
      else
        handler.on_llm_error("Invalid endpoint URL: " + raw_url)
        return
      end

    let body = tdriver.raw_chat_payload(profile.model, msgs_arr, tools_arr, system_prompt)
    let hdrs = tdriver.headers(profile.api_key)
    let raw_request = _HTTPFormatter.build_post(host, path, hdrs, body)

    let forwarder = _RawToResponseBridge(handler)
    if is_tls then
      match _sslctx
      | let ctx: SSLContext val =>
        _LLMHTTPWorker.ssl(_auth, ctx, host, port, raw_request, _RawPassThroughDriver, forwarder, cancel)
      else
        handler.on_llm_error("SSLContext unavailable for HTTPS request")
      end
    else
      _LLMHTTPWorker.plain(_auth, host, port, raw_request, _RawPassThroughDriver, forwarder, cancel)
    end

  be stream_raw_chat(
    profile: RuntimeProfile,
    messages_json: String,
    tools_json: (String | None),
    system_prompt: (String | None),
    handler: LLMRawStreamHandler,
    cancel: (CancelToken | None) = None)
  =>
    """
    Stream a tool-capable multi-turn request with live token callbacks and full event assembly.
    """
    let tdriver =
      match profile.driver
      | let td: ToolCapableDriver => td
      else
        handler.on_llm_error("Configured driver does not support tool calling")
        return
      end

    let msgs_arr =
      match JSONParser.parse(messages_json)
      | let arr: JSONArray => arr
      else
        handler.on_llm_error("Invalid messages JSON array")
        return
      end

    let tools_arr: (JSONArray | None) =
      match tools_json
      | let tj: String =>
        match JSONParser.parse(tj)
        | let arr: JSONArray => arr
        else
          handler.on_llm_error("Invalid tools JSON array")
          return
        end
      else
        None
      end

    let raw_url = tdriver.stream_endpoint(profile.base_url, profile.model)
    (let is_tls, let host, let port, let path) =
      try
        _URLParser.parse(raw_url)?
      else
        handler.on_llm_error("Invalid streaming endpoint URL: " + raw_url)
        return
      end

    let body = tdriver.raw_chat_stream_payload(profile.model, msgs_arr, tools_arr, system_prompt)
    let hdrs = tdriver.headers(profile.api_key)
    let raw_request = _HTTPFormatter.build_post(host, path, hdrs, body)

    let assembler = _RawStreamEventAssembler(tdriver, handler)
    if is_tls then
      match _sslctx
      | let ctx: SSLContext val =>
        _LLMStreamWorker.ssl(_auth, ctx, host, port, raw_request, _RawLinePassThroughDriver, assembler, cancel)
      else
        handler.on_llm_error("SSLContext unavailable for HTTPS stream")
      end
    else
      _LLMStreamWorker.plain(_auth, host, port, raw_request, _RawLinePassThroughDriver, assembler, cancel)
    end
