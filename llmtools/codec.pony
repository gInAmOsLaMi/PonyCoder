use "collections"
use "json"

primitive OpenAIToolCodec
  """
  Formats tool definitions, extracts `tool_calls`, and serializes tool result messages for OpenAI & Ollama.
  """
  fun tools_json(specs: Array[ToolSpec] val): JSONArray =>
    """
    Serialize `ToolSpec` list into OpenAI `[{"type":"function","function":{...}}]` format.
    """
    var arr = JSONArray
    for s in specs.values() do
      let fn_obj = JSONObject
        .update("name", s.name)
        .update("description", s.description)
        .update("parameters", s.parameters_json())
      let wrapper = JSONObject
        .update("type", "function")
        .update("function", fn_obj)
      arr = arr.push(wrapper)
    end
    arr

  fun extract_calls(raw_response: String): Array[ToolCall] val =>
    """
    Extract `choices[0].message.tool_calls` (or Ollama `message.tool_calls`) from a JSON response.
    """
    let out: Array[ToolCall] iso = recover iso Array[ToolCall] end
    match JSONParser.parse(raw_response)
    | let root: JSONValue =>
      let nav = JSONNav(root)
      let calls_arr =
        try
          nav("choices")(0)("message")("tool_calls").as_array()?
        else
          try
            nav("message")("tool_calls").as_array()?
          else
            return consume out
          end
        end

      var i: USize = 0
      for raw_item in calls_arr.values() do
        let item = JSONNav(raw_item)
        try
          let id: String =
            try
              item("id").as_string()?
            else
              "call_" + i.string()
            end
          let fn_nav = item("function")
          let name: String = fn_nav("name").as_string()?
          let args_str: String =
            try
              fn_nav("arguments").as_string()?
            else
              try
                JSONPrinter.print(fn_nav("arguments").as_object()?)
              else
                "{}"
              end
            end
          out.push(ToolCall(id, name, args_str))
        end
        i = i + 1
      end
    end
    consume out

  fun result_message_json(res: ToolResult): JSONObject =>
    """
    Format a `ToolResult` as an OpenAI `{"role":"tool","tool_call_id":...,"content":...}` message object.
    """
    JSONObject
      .update("role", "tool")
      .update("tool_call_id", res.call_id)
      .update("content", res.output)

primitive AnthropicToolCodec
  """
  Formats tool definitions, extracts `tool_use` blocks, and serializes `tool_result` blocks for Anthropic.
  """
  fun tools_json(specs: Array[ToolSpec] val): JSONArray =>
    """
    Serialize `ToolSpec` list into Anthropic `[{"name":...,"description":...,"input_schema":{...}}]` format.
    """
    var arr = JSONArray
    for s in specs.values() do
      let tool_obj = JSONObject
        .update("name", s.name)
        .update("description", s.description)
        .update("input_schema", s.parameters_json())
      arr = arr.push(tool_obj)
    end
    arr

  fun extract_calls(raw_response: String): Array[ToolCall] val =>
    """
    Extract all `"type": "tool_use"` content blocks from an Anthropic `/messages` response.
    """
    let out: Array[ToolCall] iso = recover iso Array[ToolCall] end
    match JSONParser.parse(raw_response)
    | let root: JSONValue =>
      let blocks =
        try
          JSONNav(root)("content").as_array()?
        else
          return consume out
        end

      for raw_block in blocks.values() do
        let block = JSONNav(raw_block)
        try
          if block("type").as_string()? == "tool_use" then
            let id: String = block("id").as_string()?
            let name: String = block("name").as_string()?
            let args_str: String =
              try
                JSONPrinter.print(block("input").as_object()?)
              else
                "{}"
              end
            out.push(ToolCall(id, name, args_str))
          end
        end
      end
    end
    consume out

  fun result_block_json(res: ToolResult): JSONObject =>
    """
    Format a `ToolResult` as an Anthropic `tool_result` content block for a `user` turn.
    """
    var obj = JSONObject
      .update("type", "tool_result")
      .update("tool_use_id", res.call_id)
      .update("content", res.output)
    if res.is_error then
      obj = obj.update("is_error", true)
    end
    obj

primitive GeminiToolCodec
  """
  Formats `functionDeclarations`, extracts `functionCall` parts, and serializes `functionResponse` parts for Gemini.
  """
  fun tools_json(specs: Array[ToolSpec] val): JSONArray =>
    """
    Serialize `ToolSpec` list into Gemini `[{"functionDeclarations":[...]}]` format.
    """
    var decls = JSONArray
    for s in specs.values() do
      let decl = JSONObject
        .update("name", s.name)
        .update("description", s.description)
        .update("parameters", s.parameters_json())
      decls = decls.push(decl)
    end
    JSONArray.push(JSONObject.update("functionDeclarations", decls))

  fun extract_calls(raw_response: String): Array[ToolCall] val =>
    """
    Extract all `functionCall` parts from `candidates[0].content.parts` in a Gemini response.
    """
    let out: Array[ToolCall] iso = recover iso Array[ToolCall] end
    match JSONParser.parse(raw_response)
    | let root: JSONValue =>
      let parts =
        try
          JSONNav(root)("candidates")(0)("content")("parts").as_array()?
        else
          return consume out
        end

      var i: USize = 0
      for raw_part in parts.values() do
        let part = JSONNav(raw_part)
        let fc = part("functionCall")
        try
          let name: String = fc("name").as_string()?
          let args_str: String =
            try
              JSONPrinter.print(fc("args").as_object()?)
            else
              "{}"
            end
          out.push(ToolCall("gemini_call_" + i.string(), name, args_str))
        end
        i = i + 1
      end
    end
    consume out

  fun result_part_json(res: ToolResult): JSONObject =>
    """
    Format a `ToolResult` as a Gemini `functionResponse` part object.
    """
    let resp_obj = JSONObject.update("result", res.output)
    let fn_resp = JSONObject
      .update("name", res.tool_name)
      .update("response", resp_obj)
    JSONObject.update("functionResponse", fn_resp)
