use "collections"
use "json"

primitive AnthropicDriver is ToolCapableDriver
  """
  Driver for Anthropic's `/messages` API (version 2026-10-21).
  """
  fun _default_max_tokens(): I64 => 4096
  fun _api_version(): String => "2026-10-21"

  fun endpoint(base_url: String, model: String): String =>
    if base_url.at("/", -1) then
      base_url + "messages"
    else
      base_url + "/messages"
    end

  fun headers(api_key: String): Map[String, String] val =>
    recover val
      let h = Map[String, String]
      h("Content-Type") = "application/json"
      h("anthropic-version") = _api_version()
      if api_key.size() > 0 then
        h("Authorization") = "Bearer " + api_key
      end
      h
    end

  fun payload(model: String, input: String): String =>
    let msg = JSONObject.update("role", "user").update("content", input)
    let body = JSONObject
      .update("model", model)
      .update("max_tokens", _default_max_tokens())
      .update("messages", JSONArray.push(msg))
    JSONPrinter.print(body)

  fun extract_output(raw_response: String): String =>
    match JSONParser.parse(raw_response)
    | let value: JSONValue =>
      try
        JSONNav(value)("content")(0)("text").as_string()?
      else
        ""
      end
    else
      ""
    end

  fun stream_payload(model: String, input: String): String =>
    let msg = JSONObject.update("role", "user").update("content", input)
    let body = JSONObject
      .update("model", model)
      .update("max_tokens", _default_max_tokens())
      .update("messages", JSONArray.push(msg))
      .update("stream", true)
    JSONPrinter.print(body)

  fun extract_stream_delta(event_data: String): String =>
    match JSONParser.parse(event_data)
    | let value: JSONValue =>
      try
        let event_type = JSONNav(value)("type").as_string()?
        if event_type == "content_block_delta" then
          JSONNav(value)("delta")("text").as_string()?
        else
          ""
        end
      else
        ""
      end
    else
      ""
    end

  fun chat_payload(model: String, messages: Array[ChatMessage] val): String =>
    _build_chat_body(model, messages, false)

  fun chat_stream_payload(model: String, messages: Array[ChatMessage] val): String =>
    _build_chat_body(model, messages, true)

  fun _build_chat_body(
    model: String,
    messages: Array[ChatMessage] val,
    is_stream: Bool)
    : String
  =>
    var arr = JSONArray
    let sys_buf = recover iso String end

    for m in messages.values() do
      match m.role
      | RoleSystem =>
        if sys_buf.size() > 0 then sys_buf.append("\n\n") end
        sys_buf.append(m.content)
      else
        let obj = JSONObject
          .update("role", m.role.string())
          .update("content", m.content)
        arr = arr.push(obj)
      end
    end

    var body = JSONObject
      .update("model", model)
      .update("max_tokens", _default_max_tokens())
      .update("messages", arr)

    let sys_str: String val = consume sys_buf
    if sys_str.size() > 0 then
      body = body.update("system", sys_str)
    end
    if is_stream then
      body = body.update("stream", true)
    end
    JSONPrinter.print(body)

  fun raw_chat_payload(
    model: String,
    messages: JSONArray,
    tools: (JSONArray | None) = None,
    system_prompt: (String | None) = None)
    : String
  =>
    _build_raw_body(model, messages, tools, system_prompt, false)

  fun raw_chat_stream_payload(
    model: String,
    messages: JSONArray,
    tools: (JSONArray | None) = None,
    system_prompt: (String | None) = None)
    : String
  =>
    _build_raw_body(model, messages, tools, system_prompt, true)

  fun _build_raw_body(
    model: String,
    messages: JSONArray,
    tools: (JSONArray | None),
    system_prompt: (String | None),
    is_stream: Bool)
    : String
  =>
    var body = JSONObject
      .update("model", model)
      .update("max_tokens", _default_max_tokens())
      .update("messages", messages)

    match system_prompt
    | let sys: String if sys.size() > 0 =>
      body = body.update("system", sys)
    end
    match tools
    | let t: JSONArray =>
      body = body.update("tools", t)
    end
    if is_stream then
      body = body.update("stream", true)
    end
    JSONPrinter.print(body)
