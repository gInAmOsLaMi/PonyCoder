use "collections"
use "json"

primitive GeminiDriver is ToolCapableDriver
  """
  Driver for Google Gemini's `:generateContent` and `:streamGenerateContent` REST APIs.
  """

  fun endpoint(base_url: String, model: String): String =>
    let prefix =
      if base_url.at("/", -1) then
        base_url + "models/"
      else
        base_url + "/models/"
      end
    prefix + model + ":generateContent"

  fun headers(api_key: String): Map[String, String] val =>
    recover val
      let h = Map[String, String]
      h("Content-Type") = "application/json"
      if api_key.size() > 0 then
        h("x-goog-api-key") = api_key
      end
      h
    end

  fun payload(model: String, input: String): String =>
    let part = JSONObject.update("text", input)
    let item = JSONObject.update("role", "user").update("parts", JSONArray.push(part))
    JSONPrinter.print(JSONObject.update("contents", JSONArray.push(item)))

  fun extract_output(raw_response: String): String =>
    match JSONParser.parse(raw_response)
    | let value: JSONValue =>
      try
        JSONNav(value)("candidates")(0)("content")("parts")(0)("text").as_string()?
      else
        ""
      end
    else
      ""
    end

  fun stream_endpoint(base_url: String, model: String): String =>
    let prefix =
      if base_url.at("/", -1) then
        base_url + "models/"
      else
        base_url + "/models/"
      end
    prefix + model + ":streamGenerateContent?alt=sse"

  fun stream_payload(model: String, input: String): String =>
    payload(model, input)

  fun extract_stream_delta(event_data: String): String =>
    extract_output(event_data)

  fun chat_payload(model: String, messages: Array[ChatMessage] val): String =>
    _build_chat_body(messages)

  fun chat_stream_payload(model: String, messages: Array[ChatMessage] val): String =>
    _build_chat_body(messages)

  fun _build_chat_body(messages: Array[ChatMessage] val): String =>
    var contents = JSONArray
    let sys_buf = recover iso String end

    for m in messages.values() do
      match m.role
      | RoleSystem =>
        if sys_buf.size() > 0 then sys_buf.append("\n\n") end
        sys_buf.append(m.content)
      else
        let gemini_role =
          match m.role
          | RoleAssistant => "model"
          else
            "user"
          end
        let part = JSONObject.update("text", m.content)
        let item = JSONObject.update("role", gemini_role).update("parts", JSONArray.push(part))
        contents = contents.push(item)
      end
    end

    var body = JSONObject.update("contents", contents)
    let sys_str: String val = consume sys_buf
    if sys_str.size() > 0 then
      let sys_part = JSONObject.update("text", sys_str)
      let sys_obj = JSONObject.update("parts", JSONArray.push(sys_part))
      body = body.update("systemInstruction", sys_obj)
    end
    JSONPrinter.print(body)

  fun raw_chat_payload(
    model: String,
    messages: JSONArray,
    tools: (JSONArray | None) = None,
    system_prompt: (String | None) = None)
    : String
  =>
    _build_raw_body(messages, tools, system_prompt)

  fun raw_chat_stream_payload(
    model: String,
    messages: JSONArray,
    tools: (JSONArray | None) = None,
    system_prompt: (String | None) = None)
    : String
  =>
    _build_raw_body(messages, tools, system_prompt)

  fun _build_raw_body(
    messages: JSONArray,
    tools: (JSONArray | None),
    system_prompt: (String | None))
    : String
  =>
    var body = JSONObject.update("contents", messages)
    match system_prompt
    | let sys: String if sys.size() > 0 =>
      let sys_part = JSONObject.update("text", sys)
      let sys_inst = JSONObject.update("parts", JSONArray.push(sys_part))
      body = body.update("systemInstruction", sys_inst)
    end
    match tools
    | let t: JSONArray =>
      body = body.update("tools", t)
    end
    JSONPrinter.print(body)
