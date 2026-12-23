use "collections"

type RegisteredTool is (ToolExecutor | AsyncToolExecutor)

class ToolRegistry
  """
  Mutable registry mapping tool names to synchronous or asynchronous tool executors.
  """
  let _tools: Map[String, RegisteredTool] = Map[String, RegisteredTool]
  let _order: Array[String] = Array[String]

  new create() =>
    """
    Initialize an empty tool registry.
    """
    None

  fun ref register(tool: ToolExecutor): ToolRegistry =>
    """
    Register or replace a synchronous `ToolExecutor`.
    """
    let s = tool.spec()
    if not _tools.contains(s.name) then
      _order.push(s.name)
    end
    _tools(s.name) = tool
    this

  fun ref register_async(tool: AsyncToolExecutor): ToolRegistry =>
    """
    Register or replace an asynchronous `AsyncToolExecutor`.
    """
    let s = tool.spec()
    if not _tools.contains(s.name) then
      _order.push(s.name)
    end
    _tools(s.name) = tool
    this

  fun requires_approval(tool_name: String): Bool =>
    """
    Return `true` if `tool_name` is registered with `requires_approval = true`.
    """
    try
      match _tools(tool_name)?
      | let st: ToolExecutor => st.spec().requires_approval
      | let at: AsyncToolExecutor => at.spec().requires_approval
      end
    else
      false
    end

  fun specs(): Array[ToolSpec] val =>
    """
    Return an immutable snapshot of all registered `ToolSpec` definitions in registration order.
    """
    let len = _order.size()
    let out: Array[ToolSpec] iso = recover iso Array[ToolSpec](len) end
    for name in _order.values() do
      try
        match _tools(name)?
        | let st: ToolExecutor => out.push(st.spec())
        | let at: AsyncToolExecutor => out.push(at.spec())
        end
      end
    end
    consume out

  fun dispatch(call: ToolCall): ToolResult =>
    """
    Execute a synchronous tool immediately. Returns an error `ToolResult` if unknown or async-only.
    """
    try
      match _tools(call.name)?
      | let st: ToolExecutor => st.execute(call)
      | let at: AsyncToolExecutor =>
        ToolResult(call.id, call.name, "Tool '" + call.name + "' is asynchronous; use dispatch_async", true)
      end
    else
      ToolResult(call.id, call.name, "Unknown tool: " + call.name, true)
    end

  fun dispatch_all(calls: ReadSeq[ToolCall] box): Array[ToolResult] val =>
    """
    Execute a batch of synchronous `ToolCall` requests sequentially.
    """
    let len = calls.size()
    let out: Array[ToolResult] iso = recover iso Array[ToolResult](len) end
    for call in calls.values() do
      out.push(dispatch(call))
    end
    consume out

  fun dispatch_async(call: ToolCall, receiver: ToolResultReceiver) =>
    """
    Execute any registered tool (synchronous or asynchronous) and deliver its result to `receiver`.
    """
    try
      match _tools(call.name)?
      | let st: ToolExecutor =>
        receiver.on_tool_result(st.execute(call))
      | let at: AsyncToolExecutor =>
        at.execute_async(call, receiver)
      end
    else
      receiver.on_tool_result(ToolResult(call.id, call.name, "Unknown tool: " + call.name, true))
    end
