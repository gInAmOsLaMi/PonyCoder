use "collections"
use "json"

interface val RequestDriver
  """
  Defines how LLM API endpoints, headers, and request payloads are formatted.
  """
  fun endpoint(base_url: String, model: String): String
    """
    Construct the target API endpoint URL from the base URL and model name.
    """

  fun headers(api_key: String): Map[String, String] val
    """
    Build the HTTP headers required for authenticating the request.
    """

  fun payload(model: String, input: String): String
    """
    Serialize the model name and input prompt into a request body string.
    """

interface val ResponseDriver
  """
  Defines how raw LLM API responses are parsed and extracted.
  """
  fun extract_output(raw_response: String): String
    """
    Parse and extract the generated text from the raw API response.
    """

interface val LLMDriver is (RequestDriver & ResponseDriver)
  """
  Combines request formatting and response parsing for an LLM provider.
  """

interface val StreamingDriver is LLMDriver
  """
  Optional driver extension for streaming token deltas (SSE or NDJSON) in real time.
  """
  fun stream_endpoint(base_url: String, model: String): String =>
    """
    Return the streaming endpoint URL (defaults to `endpoint(base_url, model)`).
    """
    endpoint(base_url, model)

  fun stream_payload(model: String, input: String): String
    """
    Serialize a single-turn streaming request body (e.g., `"stream": true`).
    """

  fun extract_stream_delta(event_data: String): String
    """
    Extract the incremental text chunk from a single SSE `data:` payload or NDJSON line.
    Returns an empty string for non-text events (e.g., `[DONE]`, `ping`, metadata).
    """

interface val ChatDriver is StreamingDriver
  """
  Driver extension supporting multi-turn message histories and system instructions.
  """
  fun chat_payload(model: String, messages: Array[ChatMessage] val): String
    """
    Serialize a multi-turn conversation history into a non-streaming request body.
    """

  fun chat_stream_payload(model: String, messages: Array[ChatMessage] val): String
    """
    Serialize a multi-turn conversation history into a streaming request body.
    """

interface val ToolCapableDriver is ChatDriver
  """
  Driver extension supporting raw JSON message histories and tool/function definitions.
  """
  fun raw_chat_payload(
    model: String,
    messages: JSONArray,
    tools: (JSONArray | None) = None,
    system_prompt: (String | None) = None)
    : String
    """
    Serialize a provider-formatted `messages` array and optional `tools` schema array.
    """

  fun raw_chat_stream_payload(
    model: String,
    messages: JSONArray,
    tools: (JSONArray | None) = None,
    system_prompt: (String | None) = None)
    : String
    """
    Serialize a provider-formatted streaming `messages` array and optional `tools` schema array.
    """
