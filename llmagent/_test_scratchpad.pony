use "pony_test"
use "llmtools"

class \nodoc\ iso _TestAgentScratchpad is UnitTest
  fun name(): String => "AgentScratchpad/plan_checklist_and_tool"

  fun apply(h: TestHelper) =>
    h.long_test(2_000_000_000)
    let pad = AgentScratchpad
    let receiver = _ScratchpadTestReceiver(h, pad)
    let tool = UpdatePlanTool(pad, {(snap: String) => receiver.on_snapshot(snap) } val)
    h.assert_false(tool.spec().requires_approval)

    let reg = recover iso ToolRegistry .> register_async(tool) end
    receiver.run_step_1(consume reg)

actor _ScratchpadTestReceiver is ToolResultReceiver
  let _h: TestHelper
  let _pad: AgentScratchpad
  var _reg: (ToolRegistry | None) = None
  var _step: USize = 0
  var _last_snap: String = ""

  new create(h: TestHelper, pad: AgentScratchpad) =>
    _h = h
    _pad = pad

  be run_step_1(reg: ToolRegistry iso) =>
    let r: ToolRegistry ref = consume reg
    r.dispatch_async(
      ToolCall(
        "p1",
        "update_plan",
        """{"step_id":"s1","description":"Inspect llmcore","status":"in_progress","notes":"Checking drivers"}"""
      ),
      this
    )
    _reg = r

  be on_snapshot(snap: String) =>
    _last_snap = snap

  be on_tool_result(result: ToolResult) =>
    _h.assert_false(result.is_error)
    _step = _step + 1
    if _step == 1 then
      _h.assert_true(result.output.contains("[~] (s1) Inspect llmcore [in_progress]"))
      _h.assert_true(result.output.contains("Notes: Checking drivers"))
      match _reg
      | let r: ToolRegistry =>
        r.dispatch_async(
          ToolCall(
            "p2",
            "update_plan",
            """{"step_id":"s1","status":"completed"}"""
          ),
          this
        )
      end
    elseif _step == 2 then
      _h.assert_true(result.output.contains("## Current Task Plan & Scratchpad"))
      _h.assert_true(result.output.contains("[x] (s1) Inspect llmcore [completed]"))
      _h.assert_true(result.output.contains("Notes: Checking drivers"))
      _pad.clear()
      _h.complete(true)
    end
