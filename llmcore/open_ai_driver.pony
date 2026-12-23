use "collections"
use "json"

primitive OpenAIDriver is ToolCapableDriver
  """
  Driver for OpenAI-compatible `/chat/completions` APIs (OpenAI, Ollama, vLLM, LM Studio).
  """

  fun endpoint(base_url: String, model: String): String =>
    """
    Append `/chat/completions` to the configured base URL.
    """
    if base_url.at("/", -1) then
      base_url + "chat/completions"
    else
      base_url + "/chat/completions"
    end

  fun headers(api_key: String): Map[String, String] val =>
    """
    Build `Content-Type` and `Authorization: Bearer` headers.
    """
    recover val
      let h = Map[String, String]
      h("Content-Type") = "application/json"
      if api_key.size() > 0 then
        h("Authorization") = "Bearer " + api_key
      end
      h
    end

  fun payload(model: String, input: String): String =>
    let msg = JSONObject.update("role", "user").update("content", input)
    let body = JSONObject.update("model", model).update("messages", JSONArray.push(msg))
    JSONPrinter.print(body)

  fun extract_output(raw_response: String): String =>
    match JSONParser.parse(raw_response)
    | let value: JSONValue =>
      try
        JSONNav(value)("choices")(0)("message")("content").as_string()?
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
      .update("messages", JSONArray.push(msg))
      .update("stream", true)
    JSONPrinter.print(body)

  fun extract_stream_delta(event_data: String): String =>
    if event_data == "[DONE]" then return "" end
    match JSONParser.parse(event_data)
    | let value: JSONValue =>
      try
        JSONNav(value)("choices")(0)("delta")("content").as_string()?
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
    for m in messages.values() do
      let obj = JSONObject
        .update("role", m.role.string())
        .update("content", m.content)
      arr = arr.push(obj)
    end

    var body = JSONObject
      .update("model", model)
      .update("messages", arr)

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
    var final_msgs = JSONArray
    match system_prompt
    | let sys: String if sys.size() > 0 =>
      final_msgs = final_msgs.push(
        JSONObject.update("role", "system").update("content", sys)
      )
    end
    for item in messages.values() do
      final_msgs = final_msgs.push(item)
    end

    var body = JSONObject
      .update("model", model)
      .update("messages", final_msgs)

    match tools
    | let t: JSONArray =>
      body = body.update("tools", t)
    end
    if is_stream then
      body = body.update("stream", true)
    end
    JSONPrinter.print(body)
