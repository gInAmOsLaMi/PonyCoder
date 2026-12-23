use "collections"
use "json"

primitive OpenAIProviderKind
  """
  Identifies OpenAI and OpenAI-compatible wire format.
  """

primitive OllamaProviderKind
  """
  Identifies Ollama native `/api/chat` wire format.
  """

primitive AnthropicProviderKind
  """
  Identifies Anthropic `/messages` wire format.
  """

primitive GeminiProviderKind
  """
  Identifies Google Gemini `:generateContent` wire format.
  """

type ToolProviderKind is
  ( OpenAIProviderKind
  | OllamaProviderKind
  | AnthropicProviderKind
  | GeminiProviderKind
  )

class ToolConversation
  """
  Manages provider-formatted JSON message history and tool schemas across multi-turn agent loops.
  """
  let _kind: ToolProviderKind
  var _messages: JSONArray = JSONArray

  new create(kind: ToolProviderKind) =>
    """
    Initialize an empty tool-capable conversation for the given provider wire format.
    """
    _kind = kind

  fun ref clear() =>
    """
    Reset the accumulated conversation messages while keeping the provider wire format.
    """
    _messages = JSONArray

  fun ref add_user_message(text: String): ToolConversation =>
    """
    Append a user text turn formatted for the configured provider.
    """
    let msg =
      match _kind
      | GeminiProviderKind =>
        let part = JSONObject.update("text", text)
        JSONObject
          .update("role", "user")
          .update("parts", JSONArray.push(part))
      else
        JSONObject
          .update("role", "user")
          .update("content", text)
      end
    _messages = _messages.push(msg)
    this

  fun ref add_assistant_text(text: String): ToolConversation =>
    """
    Append a plain assistant text turn formatted for the configured provider.
    """
    let msg =
      match _kind
      | GeminiProviderKind =>
        let part = JSONObject.update("text", text)
        JSONObject
          .update("role", "model")
          .update("parts", JSONArray.push(part))
      else
        JSONObject
          .update("role", "assistant")
          .update("content", text)
      end
    _messages = _messages.push(msg)
    this

  fun tools_json_string(specs: Array[ToolSpec] val): String val =>
    """
    Serialize `ToolSpec` definitions into the provider's JSON array string.
    """
    let arr =
      match _kind
      | AnthropicProviderKind => AnthropicToolCodec.tools_json(specs)
      | GeminiProviderKind => GeminiToolCodec.tools_json(specs)
      else
        OpenAIToolCodec.tools_json(specs)
      end
    JSONPrinter.print(arr)

  fun messages_json_string(): String val =>
    """
    Serialize the accumulated conversation messages into a JSON array string.
    """
    JSONPrinter.print(_messages)

  fun extract_calls(raw_response: String): Array[ToolCall] val =>
    """
    Extract all requested `ToolCall` items from a raw provider response.
    """
    match _kind
    | AnthropicProviderKind => AnthropicToolCodec.extract_calls(raw_response)
    | GeminiProviderKind => GeminiToolCodec.extract_calls(raw_response)
    else
      OpenAIToolCodec.extract_calls(raw_response)
    end

  fun ref record_assistant_tool_turn(raw_response: String): Bool =>
    """
    Parse the assistant's tool-call turn from `raw_response` and append it to the conversation history.
    Returns `true` if the assistant message was extracted and recorded.
    """
    match JSONParser.parse(raw_response)
    | let root: JSONValue =>
      let nav = JSONNav(root)
      match _kind
      | OpenAIProviderKind =>
        try
          let msg = nav("choices")(0)("message").as_object()?
          _messages = _messages.push(msg)
          true
        else
          false
        end
      | OllamaProviderKind =>
        try
          let msg = nav("message").as_object()?
          _messages = _messages.push(msg)
          true
        else
          false
        end
      | AnthropicProviderKind =>
        try
          let content_arr = nav("content").as_array()?
          let msg = JSONObject
            .update("role", "assistant")
            .update("content", content_arr)
          _messages = _messages.push(msg)
          true
        else
          false
        end
      | GeminiProviderKind =>
        try
          let content_obj = nav("candidates")(0)("content").as_object()?
          _messages = _messages.push(content_obj)
          true
        else
          false
        end
      end
    else
      false
    end

  fun ref add_tool_results(results: Array[ToolResult] val): ToolConversation =>
    """
    Append one or more `ToolResult` items formatted properly for the configured provider.
    """
    if results.size() == 0 then return this end

    match _kind
    | AnthropicProviderKind =>
      var blocks = JSONArray
      for r in results.values() do
        blocks = blocks.push(AnthropicToolCodec.result_block_json(r))
      end
      let user_turn = JSONObject
        .update("role", "user")
        .update("content", blocks)
      _messages = _messages.push(user_turn)
    | GeminiProviderKind =>
      var parts = JSONArray
      for r in results.values() do
        parts = parts.push(GeminiToolCodec.result_part_json(r))
      end
      let user_turn = JSONObject
        .update("role", "user")
        .update("parts", parts)
      _messages = _messages.push(user_turn)
    else
      for r in results.values() do
        _messages = _messages.push(OpenAIToolCodec.result_message_json(r))
      end
    end
    this
