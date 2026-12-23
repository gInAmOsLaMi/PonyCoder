use "collections"
use "json"
use "net"
use "time"

primitive _RawLinePassThroughDriver is StreamingDriver
  fun endpoint(base_url: String, model: String): String => base_url
  fun headers(api_key: String): Map[String, String] val => recover val Map[String, String] end
  fun payload(model: String, input: String): String => input
  fun extract_output(raw_response: String): String => raw_response
  fun stream_payload(model: String, input: String): String => input
  fun extract_stream_delta(event_data: String): String =>
    if event_data == "[DONE]" then
      ""
    else
      event_data + "\n"
    end

actor _RawStreamEventAssembler is LLMStreamHandler
  """
  Assembles streamed SSE/NDJSON events into live text tokens plus a unified JSON response object
  compatible with `OpenAIToolCodec`, `AnthropicToolCodec`, `GeminiToolCodec`, `OllamaDriver`,
  and `ResponseMetadataParser`.
  """
  let _driver: ToolCapableDriver
  let _target: LLMRawStreamHandler
  var _text_buf: String iso = recover iso String end
  let _tc_ids: Map[USize, String] = Map[USize, String]
  let _tc_names: Map[USize, String] = Map[USize, String]
  let _tc_args: Map[USize, String iso] = Map[USize, String iso]
  var _gem_parts: JSONArray = JSONArray
  var _oll_tool_calls: JSONArray = JSONArray
  var _finish_reason: String = ""
  var _prompt_tokens: I64 = 0
  var _completion_tokens: I64 = 0

  new create(driver: ToolCapableDriver, target: LLMRawStreamHandler) =>
    _driver = driver
    _target = target

  be on_llm_token(raw_line: String) =>
    let clean = raw_line.clone()
    clean.strip("\r\n")
    let event_data: String val = consume clean
    if event_data.size() == 0 then return end

    // 1. Emit incremental text token immediately
    let delta = _driver.extract_stream_delta(event_data)
    if delta.size() > 0 then
      _text_buf.append(delta)
      _target.on_llm_stream_token(delta)
    end

    // 2. Accumulate streamed tool calls, stop reason, and usage counters by provider schema
    match JSONParser.parse(event_data)
    | let root: JSONValue =>
      let nav = JSONNav(root)
      match _driver
      | OpenAIDriver =>
        try
          let fr = nav("choices")(0)("finish_reason").as_string()?
          if fr.size() > 0 then _finish_reason = fr end
        end
        try
          _prompt_tokens = nav("usage")("prompt_tokens").as_i64()?
          _completion_tokens = nav("usage")("completion_tokens").as_i64()?
        end
        try
          let tc_arr = nav("choices")(0)("delta")("tool_calls").as_array()?
          for raw_tc in tc_arr.values() do
            let tc = JSONNav(raw_tc)
            let idx =
              try
                USize.from[I64](tc("index").as_i64()?)
              else
                0
              end
            try
              let id = tc("id").as_string()?
              if id.size() > 0 then _tc_ids(idx) = id end
            end
            try
              let name = tc("function")("name").as_string()?
              if name.size() > 0 then _tc_names(idx) = name end
            end
            try
              let arg_chunk = tc("function")("arguments").as_string()?
              if not _tc_args.contains(idx) then
                _tc_args(idx) = recover iso String end
              end
              _tc_args(idx)?.append(arg_chunk)
            end
          end
        end
      | OllamaDriver =>
        try
          let dr = nav("done_reason").as_string()?
          if dr.size() > 0 then _finish_reason = dr end
        end
        try
          _prompt_tokens = nav("prompt_eval_count").as_i64()?
          _completion_tokens = nav("eval_count").as_i64()?
        end
        try
          let tc_arr = nav("message")("tool_calls").as_array()?
          for tc in tc_arr.values() do
            _oll_tool_calls = _oll_tool_calls.push(tc)
          end
        end
      | AnthropicDriver =>
        try
          let etype = nav("type").as_string()?
          if etype == "message_start" then
            try
              _prompt_tokens = nav("message")("usage")("input_tokens").as_i64()?
            end
          elseif etype == "message_delta" then
            try
              let sr = nav("delta")("stop_reason").as_string()?
              if sr.size() > 0 then _finish_reason = sr end
            end
            try
              _completion_tokens = nav("usage")("output_tokens").as_i64()?
            end
          elseif etype == "content_block_start" then
            let blk = nav("content_block")
            if blk("type").as_string()? == "tool_use" then
              let idx = USize.from[I64](nav("index").as_i64()?)
              _tc_ids(idx) = blk("id").as_string()?
              _tc_names(idx) = blk("name").as_string()?
              _tc_args(idx) = recover iso String end
            end
          elseif etype == "content_block_delta" then
            let idx = USize.from[I64](nav("index").as_i64()?)
            if nav("delta")("type").as_string()? == "input_json_delta" then
              let partial = nav("delta")("partial_json").as_string()?
              if _tc_args.contains(idx) then
                _tc_args(idx)?.append(partial)
              end
            end
          end
        end
      | GeminiDriver =>
        try
          let fr = nav("candidates")(0)("finishReason").as_string()?
          if fr.size() > 0 then _finish_reason = fr end
        end
        try
          _prompt_tokens = nav("usageMetadata")("promptTokenCount").as_i64()?
          _completion_tokens = nav("usageMetadata")("candidatesTokenCount").as_i64()?
        end
        try
          let parts = nav("candidates")(0)("content")("parts").as_array()?
          for p in parts.values() do
            _gem_parts = _gem_parts.push(p)
          end
        end
      end
    end

  be on_llm_done(ignored: String) =>
    let full_text: String val = _text_buf = recover iso String end
    let synthesized = _synthesize_response(full_text)
    _target.on_llm_stream_complete(full_text, synthesized)

  be on_llm_error(err: String) =>
    _target.on_llm_error(err)

  fun ref _synthesize_response(full_text: String): String val =>
    match _driver
    | OpenAIDriver =>
      var msg = JSONObject.update("role", "assistant")
      if full_text.size() > 0 then
        msg = msg.update("content", full_text)
      end
      if _tc_names.size() > 0 then
        var tc_arr = JSONArray
        var i: USize = 0
        while i < _tc_names.size() do
          try
            let id = _tc_ids.get_or_else(i, "call_" + i.string())
            let name = _tc_names(i)?
            let args: String val =
              try
                let buf = _tc_args.remove(i)?._2
                consume buf
              else
                "{}"
              end
            let fn_obj = JSONObject.update("name", name).update("arguments", args)
            let tc_obj = JSONObject
              .update("id", id)
              .update("type", "function")
              .update("function", fn_obj)
            tc_arr = tc_arr.push(tc_obj)
          end
          i = i + 1
        end
        msg = msg.update("tool_calls", tc_arr)
      end
      var choice = JSONObject.update("message", msg)
      let reason =
        if _finish_reason.size() > 0 then
          _finish_reason
        elseif _tc_names.size() > 0 then
          "tool_calls"
        else
          "stop"
        end
      choice = choice.update("finish_reason", reason)

      var root = JSONObject.update("choices", JSONArray.push(choice))
      if (_prompt_tokens > 0) or (_completion_tokens > 0) then
        let usage = JSONObject
          .update("prompt_tokens", _prompt_tokens)
          .update("completion_tokens", _completion_tokens)
          .update("total_tokens", _prompt_tokens + _completion_tokens)
        root = root.update("usage", usage)
      end
      JSONPrinter.print(root)

    | OllamaDriver =>
      var msg = JSONObject
        .update("role", "assistant")
        .update("content", full_text)
      if _oll_tool_calls.size() > 0 then
        msg = msg.update("tool_calls", _oll_tool_calls)
      end
      let reason =
        if _finish_reason.size() > 0 then
          _finish_reason
        elseif _oll_tool_calls.size() > 0 then
          "tool_calls"
        else
          "stop"
        end
      var root = JSONObject
        .update("message", msg)
        .update("done_reason", reason)
      if (_prompt_tokens > 0) or (_completion_tokens > 0) then
        root = root
          .update("prompt_eval_count", _prompt_tokens)
          .update("eval_count", _completion_tokens)
      end
      JSONPrinter.print(root)

    | AnthropicDriver =>
      var content = JSONArray
      if full_text.size() > 0 then
        content = content.push(JSONObject.update("type", "text").update("text", full_text))
      end
      if _tc_names.size() > 0 then
        for (idx, name) in _tc_names.pairs() do
          let id = _tc_ids.get_or_else(idx, "toolu_" + idx.string())
          let raw_args: String val =
            try
              let buf = _tc_args.remove(idx)?._2
              consume buf
            else
              "{}"
            end
          let input_obj =
            match JSONParser.parse(raw_args)
            | let obj: JSONObject => obj
            else
              JSONObject
            end
          let block = JSONObject
            .update("type", "tool_use")
            .update("id", id)
            .update("name", name)
            .update("input", input_obj)
          content = content.push(block)
        end
      end
      let reason =
        if _finish_reason.size() > 0 then
          _finish_reason
        elseif _tc_names.size() > 0 then
          "tool_use"
        else
          "end_turn"
        end
      var root = JSONObject
        .update("role", "assistant")
        .update("content", content)
        .update("stop_reason", reason)
      if (_prompt_tokens > 0) or (_completion_tokens > 0) then
        let usage = JSONObject
          .update("input_tokens", _prompt_tokens)
          .update("output_tokens", _completion_tokens)
        root = root.update("usage", usage)
      end
      JSONPrinter.print(root)

    | GeminiDriver =>
      var parts = JSONArray
      if full_text.size() > 0 then
        parts = parts.push(JSONObject.update("text", full_text))
      end
      var has_call = false
      for p in _gem_parts.values() do
        let pnav = JSONNav(p)
        try
          let _ = pnav("functionCall")("name").as_string()?
          parts = parts.push(p)
          has_call = true
        end
      end
      let content_obj = JSONObject.update("role", "model").update("parts", parts)
      let reason =
        if _finish_reason.size() > 0 then
          _finish_reason
        elseif has_call then
          "tool_calls"
        else
          "STOP"
        end
      let cand = JSONObject
        .update("content", content_obj)
        .update("finishReason", reason)
      var root = JSONObject.update("candidates", JSONArray.push(cand))
      if (_prompt_tokens > 0) or (_completion_tokens > 0) then
        let usage = JSONObject
          .update("promptTokenCount", _prompt_tokens)
          .update("candidatesTokenCount", _completion_tokens)
          .update("totalTokenCount", _prompt_tokens + _completion_tokens)
        root = root.update("usageMetadata", usage)
      end
      JSONPrinter.print(root)
    else
      "{}"
    end

actor _LLMStreamWorker is (TCPConnectionActor & ClientLifecycleEventReceiver[RuntimeBackend, RuntimeAsio] & CancelableWorker)
  var _tcp: TCPConnection = TCPConnection.none()
  let _auth: TCPConnectAuth
  let _sslctx: (SSLContext val | None)
  let _host: String
  let _port: String
  let _request: String
  let _driver: StreamingDriver
  let _handler: LLMStreamHandler
  let _cancel: (CancelToken | None)
  let _timers: Timers
  let _max_retries: USize
  var _attempt: USize = 0
  var _raw_buf: String iso = recover iso String end
  var _line_buf: String iso = recover iso String end
  var _full_output: String iso = recover iso String end
  var _headers_parsed: Bool = false
  var _is_chunked: Bool = false
  var _status: U16 = 0
  var _chunk_remaining: USize = 0
  var _reading_chunk_size: Bool = true
  var _finished: Bool = false
  var _aborted: Bool = false

  new plain(
    auth: TCPConnectAuth,
    host: String,
    port: String,
    request: String,
    driver: StreamingDriver,
    handler: LLMStreamHandler,
    cancel: (CancelToken | None) = None,
    timers: Timers = Timers,
    max_retries: USize = 2)
  =>
    _auth = auth
    _sslctx = None
    _host = host
    _port = port
    _request = request
    _driver = driver
    _handler = handler
    _cancel = cancel
    _timers = timers
    _max_retries = max_retries
    match _cancel
    | let c: CancelToken => c.attach(this)
    end
    _connect()

  new ssl(
    auth: TCPConnectAuth,
    sslctx: SSLContext val,
    host: String,
    port: String,
    request: String,
    driver: StreamingDriver,
    handler: LLMStreamHandler,
    cancel: (CancelToken | None) = None,
    timers: Timers = Timers,
    max_retries: USize = 2)
  =>
    _auth = auth
    _sslctx = sslctx
    _host = host
    _port = port
    _request = request
    _driver = driver
    _handler = handler
    _cancel = cancel
    _timers = timers
    _max_retries = max_retries
    match _cancel
    | let c: CancelToken => c.attach(this)
    end
    _connect()

  fun ref _connect() =>
    if _aborted or _finished then return end
    _raw_buf = recover iso String end
    _line_buf = recover iso String end
    _full_output = recover iso String end
    _headers_parsed = false
    _is_chunked = false
    _status = 0
    _chunk_remaining = 0
    _reading_chunk_size = true

    match _sslctx
    | let ctx: SSLContext val =>
      _tcp = TCPConnection.ssl_client(_auth, ctx, _host, _port, "", this, this)
    else
      _tcp = TCPConnection.client(_auth, _host, _port, "", this, this)
    end

  be abort_request() =>
    if _finished or _aborted then return end
    _aborted = true
    _finished = true
    _tcp.close()
    _handler.on_llm_error("Stream cancelled")

  be _retry_now() =>
    if _aborted or _finished then return end
    _connect()

  fun ref _connection(): TCPConnection =>
    _tcp

  fun ref _on_connected() =>
    if _aborted then
      _tcp.close()
      return
    end
    _tcp.send(_request)

  fun ref _on_received(data: Array[U8] iso): ReadAction =>
    if _finished or _aborted then return KeepReading end
    _raw_buf.append(consume data)

    if not _headers_parsed then
      let snap: String val = _raw_buf.clone()
      try
        let split_idx = snap.find("\r\n\r\n")?
        let header_block = snap.trim(0, USize.from[ISize](split_idx))
        _status = _parse_status(header_block)
        _is_chunked = header_block.lower().contains("transfer-encoding: chunked")
        _headers_parsed = true

        let remainder = snap.trim(USize.from[ISize](split_idx) + 4)
        _raw_buf = recover iso String end
        _raw_buf.append(remainder)
      else
        return KeepReading
      end
    end

    if (_status < 200) or (_status >= 300) then
      return KeepReading
    end

    if _is_chunked then
      _drain_chunked()
    else
      let plain_data: String val = _raw_buf = recover iso String end
      _feed_lines(plain_data)
    end
    KeepReading

  fun ref _drain_chunked() =>
    while true do
      let snap: String val = _raw_buf.clone()
      if _reading_chunk_size then
        try
          let crlf = snap.find("\r\n")?
          let hex_line = snap.trim(0, USize.from[ISize](crlf))
          let semi = try hex_line.find(";")? else ISize.from[USize](hex_line.size()) end
          let size_str = hex_line.trim(0, USize.from[ISize](semi)).clone()
          size_str.strip()
          _chunk_remaining = size_str.usize(16)?
          let rest = snap.trim(USize.from[ISize](crlf) + 2)
          _raw_buf = recover iso String end
          _raw_buf.append(rest)
          if _chunk_remaining == 0 then
            _complete_stream()
            return
          end
          _reading_chunk_size = false
        else
          return
        end
      else
        if snap.size() < (_chunk_remaining + 2) then
          return
        end
        let payload_chunk = snap.trim(0, _chunk_remaining)
        let rest = snap.trim(_chunk_remaining + 2)
        _raw_buf = recover iso String end
        _raw_buf.append(rest)
        _reading_chunk_size = true
        _feed_lines(payload_chunk)
      end
    end

  fun ref _feed_lines(fragment: String) =>
    _line_buf.append(fragment)
    while true do
      let snap: String val = _line_buf.clone()
      try
        let nl = snap.find("\n")?
        let raw_line = snap.trim(0, USize.from[ISize](nl)).clone()
        raw_line.strip("\r")
        let rest = snap.trim(USize.from[ISize](nl) + 1)
        _line_buf = recover iso String end
        _line_buf.append(rest)
        _handle_event_line(consume raw_line)
      else
        break
      end
    end

  fun ref _handle_event_line(line: String) =>
    if line.size() == 0 then return end
    let payload_str =
      if line.compare_sub("data: ", 6) == Equal then
        line.trim(6)
      elseif line.compare_sub("data:", 5) == Equal then
        line.trim(5)
      else
        line
      end

    if payload_str.size() == 0 then return end
    let delta = _driver.extract_stream_delta(payload_str)
    if delta.size() > 0 then
      _full_output.append(delta)
      _handler.on_llm_token(delta)
    end

  fun ref _on_closed() =>
    if _finished or _aborted then return end
    if not _headers_parsed then
      _finished = true
      _handler.on_llm_error("Stream closed before HTTP headers were received")
      return
    end
    if (_status < 200) or (_status >= 300) then
      if _RetryPolicy.is_transient(_status) and (_attempt < _max_retries) then
        _attempt = _attempt + 1
        let delay = _RetryPolicy.backoff_ns(_attempt)
        let timer = Timer(_StreamWorkerRetryNotify(this), delay, 0)
        _timers(consume timer)
        return
      end
      _finished = true
      let err_body: String val = _raw_buf = recover iso String end
      _handler.on_llm_error("HTTP " + _status.string() + ": " + err_body)
      return
    end
    let trailing: String val = _line_buf = recover iso String end
    if trailing.size() > 0 then
      let trimmed = trailing.clone()
      trimmed.strip("\r\n ")
      _handle_event_line(consume trimmed)
    end
    _complete_stream()

  fun ref _complete_stream() =>
    if _finished or _aborted then return end
    _finished = true
    let total: String val = _full_output = recover iso String end
    _handler.on_llm_done(total)
    _tcp.close()

  fun ref _on_connection_failure(reason: ConnectionFailureReason) =>
    if (not _finished) and (not _aborted) then
      _finished = true
      let detail: String =
        match reason
        | ConnectionFailedDNS => "DNS lookup failed for " + _host
        | ConnectionFailedTCP => "TCP connection failed to " + _host
        | ConnectionFailedSSL => "TLS handshake failed with " + _host
        else
          "Connection failed to " + _host
        end
      _handler.on_llm_error(detail)
    end

  fun _parse_status(header_block: String): U16 =>
    try
      let sp1 = header_block.find(" ")?
      let rest = header_block.trim(USize.from[ISize](sp1) + 1)
      let sp2 = rest.find(" ")?
      rest.trim(0, USize.from[ISize](sp2)).u16()?
    else
      0
    end

class _StreamWorkerRetryNotify is TimerNotify
  let _worker: _LLMStreamWorker

  new iso create(worker: _LLMStreamWorker) =>
    _worker = worker

  fun ref apply(timer: Timer, count: U64): Bool =>
    _worker._retry_now()
    false
