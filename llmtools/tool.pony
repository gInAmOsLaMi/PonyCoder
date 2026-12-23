use "collections"
use "json"

class val ToolSpec
  """
  Immutable metadata, parameter schema, and safety policy describing a callable tool.
  """
  let name: String
  let description: String
  let params: Array[ToolParam] val
  let requires_approval: Bool

  new val create(
    name': String,
    description': String,
    params': Array[ToolParam] val = recover val Array[ToolParam] end,
    requires_approval': Bool = false)
  =>
    """
    Create a tool specification with a unique name, description, parameter list, and approval policy.
    """
    name = name'
    description = description'
    params = params'
    requires_approval = requires_approval'

  fun parameters_json(): JSONObject =>
    """
    Render this tool's parameter list as a JSON Schema object.
    """
    ToolSchema.build(params)

class val ToolCall
  """
  Represents a single tool invocation requested by an LLM.
  """
  let id: String
  let name: String
  let arguments_json: String

  new val create(id': String, name': String, arguments_json': String) =>
    """
    Create a tool call with provider call ID, tool name, and raw JSON arguments string.
    """
    id = id'
    name = name'
    arguments_json = arguments_json'

  fun parse_args(): JSONValue ? =>
    """
    Parse `arguments_json` into a `JSONValue` for inspection via `JSONNav`.
    """
    match JSONParser.parse(arguments_json)
    | let v: JSONValue => v
    else
      error
    end

class val ToolResult
  """
  Represents the output produced after executing a `ToolCall`.
  """
  let call_id: String
  let tool_name: String
  let output: String
  let is_error: Bool

  new val create(
    call_id': String,
    tool_name': String,
    output': String,
    is_error': Bool = false)
  =>
    """
    Create a tool execution result linked to `call_id'`.
    """
    call_id = call_id'
    tool_name = tool_name'
    output = output'
    is_error = is_error'

interface val ToolExecutor
  """
  Synchronous tool implementation registered inside `ToolRegistry`.
  """
  fun spec(): ToolSpec
    """
    Return the `ToolSpec` advertised to the LLM.
    """

  fun execute(call: ToolCall): ToolResult
    """
    Execute the tool using `call.arguments_json` and return a `ToolResult`.
    """

interface tag ToolResultReceiver
  """
  Callback interface notified asynchronously when a tool finishes executing.
  """
  be on_tool_result(result: ToolResult)
    """
    Called with the `ToolResult` once execution completes or fails.
    """

interface val AsyncToolExecutor
  """
  Asynchronous tool implementation (e.g., subprocess execution) registered inside `ToolRegistry`.
  """
  fun spec(): ToolSpec
    """
    Return the `ToolSpec` advertised to the LLM.
    """

  fun execute_async(call: ToolCall, receiver: ToolResultReceiver)
    """
    Start executing `call` asynchronously and deliver the `ToolResult` to `receiver`.
    """
