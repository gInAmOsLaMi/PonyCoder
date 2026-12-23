use "collections"
use "files"
use "json"
use "llmcore"
use "llmtools"

interface tag AgentEventListener
  """
  Receives real-time streaming tokens, approval prompts, tool notifications, final answers, and errors.
  """
  be on_agent_token(token: String)
    """
    Notified incrementally as text tokens arrive from the LLM stream.
    """

  be on_agent_approval_required(call: ToolCall)
    """
    Notified when a tool with `requires_approval = true` needs user confirmation before execution.
    Listener must reply by calling `agent.approve_tool(call.id)` or `agent.deny_tool(call.id)`.
    """

  be on_agent_tool_call(call: ToolCall)
    """
    Notified just before a tool is executed.
    """

  be on_agent_tool_result(result: ToolResult)
    """
    Notified after a tool finishes executing.
    """

  be on_agent_response(text: String)
    """
    Notified when the agent completes its turn with the final accumulated response.
    """

  be on_agent_error(err: String)
    """
    Notified if an LLM request fails, is cancelled, or reaches the step limit.
    """

actor CoderAgent is (LLMRawStreamHandler & ToolResultReceiver)
  """
  Autonomous multi-turn coding agent actor that streams responses, maintains a task plan scratchpad,
  tracks token usage, compacts oversized context windows, enforces tool approvals, and supports cancellation.
  """
  let _client: LLMClient
  let _profile: RuntimeProfile
  let _kind: ToolProviderKind
  let _registry: ToolRegistry
  let _pad: AgentScratchpad
  let _conversation: ToolConversation
  let _listener: AgentEventListener
  let _system_prompt: String
  let _max_steps: USize
  let _max_context_chars: USize

  var _plan_snapshot: String = ""
  var _auto_approve: Bool
  var _busy: Bool = false
  var _cancelled: Bool = false
  var _active_cancel: (CancelToken | None) = None
  var _steps_taken: USize = 0
  var _pending_calls: USize = 0
  let _awaiting_approval: Map[String, ToolCall] = Map[String, ToolCall]
  var _batch_results: Array[ToolResult] iso = recover iso Array[ToolResult] end
  var _total_prompt_tokens: USize = 0
  var _total_completion_tokens: USize = 0

  new create(
    client: LLMClient,
    profile: RuntimeProfile,
    kind: ToolProviderKind,
    registry: ToolRegistry iso,
    listener: AgentEventListener,
    system_prompt: String = "You are PonyCoder, an expert Pony software engineer. Use the provided tools to inspect files, make edits, and run `ponyc` or tests to verify your work before answering. For multi-step tasks, use `update_plan` to track subtasks.",
    max_steps: USize = 15,
    auto_approve: Bool = false,
    max_context_chars: USize = 48_000)
  =>
    """
    Initialize a new `CoderAgent` bound to an `LLMClient`, `RuntimeProfile`, and `ToolRegistry`.
    """
    _client = client
    _profile = profile
    _kind = kind
    _conversation = ToolConversation(kind)
    _pad = AgentScratchpad
    let self: CoderAgent = this
    let plan_tool = UpdatePlanTool(_pad, {(snap: String) => self._on_plan_updated(snap) } val)
    let reg = consume registry
    reg.register_async(plan_tool)
    _registry = consume reg
    _listener = listener
    _system_prompt = system_prompt
    _max_steps = max_steps
    _auto_approve = auto_approve
    _max_context_chars = max_context_chars

  be _on_plan_updated(snap: String) =>
    """
    Update the cached scratchpad snapshot injected into the system prompt.
    """
    _plan_snapshot = snap

  be set_auto_approve(enabled: Bool) =>
    """
    Enable or disable automatic approval for tools with `requires_approval = true`.
    """
    _auto_approve = enabled

  be approve_tool(call_id: String) =>
    """
    Approve and execute a pending tool call awaiting user confirmation.
    """
    if _cancelled then return end
    try
      (_, let call) = _awaiting_approval.remove(call_id)?
      _listener.on_agent_tool_call(call)
      _registry.dispatch_async(call, this)
    end

  be deny_tool(call_id: String, reason: String = "User denied tool execution") =>
    """
    Reject a pending tool call and feed a denial error result back to the LLM.
    """
    if _cancelled then return end
    try
      (_, let call) = _awaiting_approval.remove(call_id)?
      on_tool_result(ToolResult(call.id, call.name, reason, true))
    end

  be cancel() =>
    """
    Cancel the currently running LLM request or tool loop immediately.
    """
    if not _busy then return end
    _cancelled = true
    _busy = false
    _pending_calls = 0
    _awaiting_approval.clear()
    _batch_results = recover iso Array[ToolResult] end
    match _active_cancel
    | let tok: CancelToken =>
      tok.cancel()
      _active_cancel = None
    end
    _listener.on_agent_error("Cancelled by user")

  be reset() =>
    """
    Clear conversation history, task plan scratchpad, and token counters if the agent is idle.
    """
    if _busy then
      _listener.on_agent_error("Cannot reset while agent is busy")
      return
    end
    _conversation.clear()
    _pad.clear()
    _plan_snapshot = ""
    _steps_taken = 0
    _total_prompt_tokens = 0
    _total_completion_tokens = 0

  be prompt(user_input: String) =>
    """
    Start a new user turn in the ongoing conversation and run the tool loop until a final answer.
    """
    if _busy then
      _listener.on_agent_error("Agent is currently processing a turn")
      return
    end

    _busy = true
    _cancelled = false
    _steps_taken = 0
    _awaiting_approval.clear()
    _conversation.add_user_message(user_input)
    _dispatch_llm_turn()

  fun ref _dispatch_llm_turn() =>
    if _cancelled then return end
    if _steps_taken >= _max_steps then
      _busy = false
      _active_cancel = None
      _listener.on_agent_error("Stopped after reaching max tool-loop steps (" + _max_steps.string() + ")")
      return
    end

    _steps_taken = _steps_taken + 1
    let raw_msgs_json = _conversation.messages_json_string()
    let msgs_json = _ContextWindowCompactor.compact(_kind, raw_msgs_json, _max_context_chars)
    let tools_json = _conversation.tools_json_string(_registry.specs())
    let full_system_prompt: String = _system_prompt + _plan_snapshot
    let tok = CancelToken
    _active_cancel = tok

    _client.stream_raw_chat(
      _profile,
      msgs_json,
      tools_json,
      full_system_prompt,
      this,
      tok
    )

  be on_llm_stream_token(token: String) =>
    """
    Forward incremental streaming text tokens to the listener unless cancelled.
    """
    if _cancelled then return end
    _listener.on_agent_token(token)

  be on_llm_stream_complete(full_text: String, synthesized_raw_json: String) =>
    """
    Handle completion of a streamed turn, recording metadata and dispatching or requesting approval for tools.
    """
    if _cancelled then return end
    _active_cancel = None

    let meta = ResponseMetadataParser.parse(synthesized_raw_json)
    _total_prompt_tokens = _total_prompt_tokens + meta.usage.prompt_tokens
    _total_completion_tokens = _total_completion_tokens + meta.usage.completion_tokens

    let calls = _conversation.extract_calls(synthesized_raw_json)
    if calls.size() == 0 then
      if full_text.size() > 0 then
        let output_text =
          if meta.is_truncated() then
            full_text + "\n\n[Warning: response truncated at max token limit]"
          else
            full_text
          end
        _conversation.add_assistant_text(output_text)
        _busy = false
        _listener.on_agent_response(output_text)
      else
        _busy = false
        _listener.on_agent_error("Empty streaming response from model")
      end
      return
    end

    if meta.is_truncated() then
      _busy = false
      _listener.on_agent_error("Model tool call was truncated at max_tokens limit; cannot execute partial arguments")
      return
    end

    if not _conversation.record_assistant_tool_turn(synthesized_raw_json) then
      _busy = false
      _listener.on_agent_error("Failed to record assistant tool turn from stream")
      return
    end

    _pending_calls = calls.size()
    _batch_results = recover iso Array[ToolResult](_pending_calls) end

    for call in calls.values() do
      if (not _auto_approve) and _registry.requires_approval(call.name) then
        _awaiting_approval(call.id) = call
        _listener.on_agent_approval_required(call)
      else
        _listener.on_agent_tool_call(call)
        _registry.dispatch_async(call, this)
      end
    end

  be on_tool_result(result: ToolResult) =>
    """
    Collect tool execution results and advance the agent loop once all parallel calls complete.
    """
    if _cancelled then return end
    _listener.on_agent_tool_result(result)
    _batch_results.push(result)

    if _pending_calls > 0 then
      _pending_calls = _pending_calls - 1
    end

    if _pending_calls == 0 then
      let completed: Array[ToolResult] val = _batch_results = recover iso Array[ToolResult] end
      _conversation.add_tool_results(completed)
      _dispatch_llm_turn()
    end

  be on_llm_error(err: String) =>
    """
    Abort the current turn and report the error to the listener unless already cancelled.
    """
    if _cancelled then return end
    _busy = false
    _active_cancel = None
    _listener.on_agent_error(err)

primitive _ContextWindowCompactor
  """
  Sliding-window context compactor operating on serialized provider JSON message arrays.
  Preserves the initial user message and recent assistant/tool turn pairs without orphaning tool results.
  """
  fun compact(
    kind: ToolProviderKind,
    messages_json: String,
    max_chars: USize,
    keep_recent: USize = 8)
    : String val
  =>
    if messages_json.size() <= max_chars then
      return messages_json
    end

    let arr =
      match JSONParser.parse(messages_json)
      | let a: JSONArray => a
      else
        return messages_json
      end

    let total = arr.size()
    if total <= (keep_recent + 2) then
      return messages_json
    end

    var cut_idx = total - keep_recent
    while (cut_idx > 1) and _is_tool_response_turn(kind, arr, cut_idx) do
      cut_idx = cut_idx - 1
    end

    if cut_idx <= 1 then
      return messages_json
    end

    let dropped = cut_idx - 1
    var compacted = JSONArray

    try
      compacted = compacted.push(arr(0)?)
    end

    let notice: String = "[Context compacted: " + dropped.string() + " earlier messages omitted to fit context window.]"
    compacted = compacted.push(_make_notice_message(kind, notice))

    var i = cut_idx
    while i < total do
      try
        compacted = compacted.push(arr(i)?)
      end
      i = i + 1
    end

    JSONPrinter.print(compacted)

  fun _is_tool_response_turn(kind: ToolProviderKind, arr: JSONArray, idx: USize): Bool =>
    try
      let item = arr(idx)?
      let nav = JSONNav(item)
      match kind
      | AnthropicProviderKind =>
        if nav("role").as_string()? == "user" then
          nav("content")(0)("type").as_string()? == "tool_result"
        else
          false
        end
      | GeminiProviderKind =>
        try
          let _ = nav("parts")(0)("functionResponse")("name").as_string()?
          true
        else
          false
        end
      else
        nav("role").as_string()? == "tool"
      end
    else
      false
    end

  fun _make_notice_message(kind: ToolProviderKind, text: String): JSONObject =>
    match kind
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