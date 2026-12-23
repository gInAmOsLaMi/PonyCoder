use "collections"
use "json"

primitive OllamaDriver is ToolCapableDriver
  """
  Driver for Ollama's native `/api/chat` REST endpoint (e.g., `http://localhost:11434`).
  """

  fun endpoint(base_url: String, model: String): String =>
    """
    Append `/api/chat` to the configured Ollama host URL.
    """
    if base_url.at("/", -1) then
      base_url + "api/chat"
    else
      base_url + "/api/chat"
    end

  fun headers(api_key: String): Map[String, String] val =>
    """
    Build `Content-Type` header (and optional `Authorization: Bearer` if behind a reverse proxy).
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
    """
    Serialize a non-streaming single-turn user prompt into an Ollama `/api/chat` JSON body.
    """
    let msg = JSONObject
      .update("role", "user")
      .update("content", input)

    let messages = JSONArray.push(msg)

    let body = JSONObject
      .update("model", model)
      .update("messages", messages)
      .update("stream", false)

    JSONPrinter.print(body)

  fun extract_output(raw_response: String): String =>
    """
    Extract `message.content` from a raw Ollama `/api/chat` JSON response.
    Returns an empty string if parsing fails or fields are missing.
    """
    match JSONParser.parse(raw_response)
    | let value: JSONValue =>
      try
        JSONNav(value)("message")("content").as_string()?
      else
        ""
      end
    else
      ""
    end

  fun stream_payload(model: String, input: String): String =>
    """
    Serialize a streaming Ollama `/api/chat` JSON body (`"stream": true`).
    """
    let msg = JSONObject
      .update("role", "user")
      .update("content", input)

    let messages = JSONArray.push(msg)

    let body = JSONObject
      .update("model", model)
      .update("messages", messages)
      .update("stream", true)

    JSONPrinter.print(body)

  fun extract_stream_delta(event_data: String): String =>
    """
    Extract `message.content` from a single Ollama NDJSON line.
    """
    extract_output(event_data)

  fun chat_payload(model: String, messages: Array[ChatMessage] val): String =>
    """
    Serialize a multi-turn chat history into a non-streaming Ollama `/api/chat` JSON body.
    """
    _build_chat_body(model, messages, false)

  fun chat_stream_payload(model: String, messages: Array[ChatMessage] val): String =>
    """
    Serialize a multi-turn chat history into a streaming Ollama `/api/chat` JSON body.
    """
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

    let body = JSONObject
      .update("model", model)
      .update("messages", arr)
      .update("stream", is_stream)

    JSONPrinter.print(body)

  fun raw_chat_payload(
    model: String,
    messages: JSONArray,
    tools: (JSONArray | None) = None,
    system_prompt: (String | None) = None)
    : String
  =>
    """
    Serialize an Ollama `/api/chat` body with optional `system_prompt` and `tools` (`stream: false`).
    """
    _build_raw_body(model, messages, tools, system_prompt, false)

  fun raw_chat_stream_payload(
    model: String,
    messages: JSONArray,
    tools: (JSONArray | None) = None,
    system_prompt: (String | None) = None)
    : String
  =>
    """
    Serialize a streaming Ollama `/api/chat` body with optional `system_prompt` and `tools` (`stream: true`).
    """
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
      .update("stream", is_stream)

    match tools
    | let t: JSONArray =>
      body = body.update("tools", t)
    end
    JSONPrinter.print(body)
