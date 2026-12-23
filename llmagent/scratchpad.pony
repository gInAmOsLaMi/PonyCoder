use "collections"
use "json"
use "llmtools"

class val PlanStep
  """
  Immutable representation of a single subtask in `AgentScratchpad`.
  """
  let id: String
  let description: String
  let status: String

  new val create(id': String, description': String, status': String = "pending") =>
    """
    Create a plan subtask with `id'`, `description'`, and `status'` (`pending` | `in_progress` | `completed` | `blocked`).
    """
    id = id'
    description = description'
    status = status'

  fun render(): String =>
    """
    Render this subtask as a markdown checkbox line.
    """
    let box_str =
      match status
      | "completed" => "[x]"
      | "in_progress" => "[~]"
      | "blocked" => "[!]"
      else
        "[ ]"
      end
    box_str + " (" + id + ") " + description + " [" + status + "]"

actor AgentScratchpad
  """
  Actor storing a structured checklist and working notes across multi-step agent turns.
  """
  let _order: Array[String] = Array[String]
  let _steps: Map[String, PlanStep] = Map[String, PlanStep]
  var _notes: String = ""

  new create() =>
    """
    Initialize an empty scratchpad actor.
    """
    None

  be clear() =>
    """
    Clear all subtasks and notes.
    """
    _order.clear()
    _steps.clear()
    _notes = ""

  be apply_update(
    should_clear: Bool,
    step_id: String,
    description: String,
    status: String,
    notes: String,
    callback: {(String)} val)
  =>
    """
    Atomically update subtasks/notes and pass the newly rendered checklist to `callback`.
    """
    if should_clear then
      _order.clear()
      _steps.clear()
      _notes = ""
    end

    if step_id.size() > 0 then
      let final_desc =
        if description.size() > 0 then
          description
        else
          try
            _steps(step_id)?.description
          else
            step_id
          end
        end
      if not _steps.contains(step_id) then
        _order.push(step_id)
      end
      _steps(step_id) = PlanStep(step_id, final_desc, status)
    end

    if notes.size() > 0 then
      _notes = notes
    end

    callback(_render())

  fun _render(): String =>
    if (_order.size() == 0) and (_notes.size() == 0) then
      return ""
    end

    let out = recover iso String end
    out.append("\n\n## Current Task Plan & Scratchpad\n")
    for id in _order.values() do
      try
        out.append("- " + _steps(id)?.render() + "\n")
      end
    end
    if _notes.size() > 0 then
      out.append("Notes: " + _notes + "\n")
    end
    consume out

class val UpdatePlanTool is AsyncToolExecutor
  """
  Asynchronous read-only tool allowing `CoderAgent` to update its `AgentScratchpad` actor.
  """
  let _pad: AgentScratchpad
  let _on_snapshot: {(String)} val

  new val create(pad: AgentScratchpad, on_snapshot: {(String)} val = {(s: String) => None }) =>
    """
    Bind this tool to an `AgentScratchpad` actor and optional snapshot observer.
    """
    _pad = pad
    _on_snapshot = on_snapshot

  fun spec(): ToolSpec =>
    """
    Return the `update_plan` schema specification (`requires_approval = false`).
    """
    ToolSpec(
      "update_plan",
      "Create or update the structured subtask checklist and scratchpad notes for multi-step tasks.",
      [
        ToolParam("step_id", "string", "Short identifier for the subtask (e.g. 'step_1')", false)
        ToolParam("description", "string", "Description of the subtask", false)
        ToolParam("status", "string", "Subtask status: 'pending', 'in_progress', 'completed', or 'blocked'", false)
        ToolParam("notes", "string", "Optional working notes or findings to preserve across turns", false)
        ToolParam("clear", "boolean", "If true, reset the plan before applying updates", false)
      ],
      false
    )

  fun execute_async(call: ToolCall, receiver: ToolResultReceiver) =>
    """
    Send the plan update to `AgentScratchpad` and deliver the rendered checklist to `receiver`.
    """
    let args =
      try
        call.parse_args()?
      else
        receiver.on_tool_result(ToolResult(call.id, call.name, "Invalid JSON arguments for update_plan", true))
        return
      end

    let nav = JSONNav(args)
    let should_clear: Bool = try nav("clear").as_bool()? else false end
    let step_id: String = try nav("step_id").as_string()? else "" end
    let desc: String = try nav("description").as_string()? else "" end
    let status: String = try nav("status").as_string()? else "pending" end
    let notes: String = try nav("notes").as_string()? else "" end

    let call_id = call.id
    let call_name = call.name
    let obs = _on_snapshot

    _pad.apply_update(
      should_clear,
      step_id,
      desc,
      status,
      notes,
      {(rendered: String) =>
        obs(rendered)
        let msg = if rendered.size() == 0 then "Plan cleared." else rendered end
        receiver.on_tool_result(ToolResult(call_id, call_name, msg))
      } val
    )
