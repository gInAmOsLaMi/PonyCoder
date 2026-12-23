use "collections"
use "json"
use "pony_test"

actor \nodoc\ Main is TestList
  new create(env: Env) =>
    PonyTest(env, this)

  new make() =>
    None

  fun tag tests(test: PonyTest) =>
    test(_TestToolRegistryDispatch)
    test(_TestOpenAIToolCodec)
    test(_TestAnthropicToolCodec)
    test(_TestGeminiToolCodec)
    test(_TestBuiltinCodingTools)
    test(_TestRunCommandTool)
    test(_TestToolConversationProviders)
    test(_TestSearchFilesTool)
    test(_TestRunCommandTimeout)

primitive _ReadFileMockTool is ToolExecutor
  fun spec(): ToolSpec =>
    ToolSpec(
      "read_file",
      "Read contents of a file on disk",
      [
        ToolParam("path", "string", "Relative file path", true)
        ToolParam("max_lines", "integer", "Optional line limit", false)
      ]
    )

  fun execute(call: ToolCall): ToolResult =>
    try
      let args = call.parse_args()?
      let path = JSONNav(args)("path").as_string()?
      ToolResult(call.id, call.name, "contents of " + path)
    else
      ToolResult(call.id, call.name, "Missing required 'path' argument", true)
    end

class \nodoc\ iso _TestToolRegistryDispatch is UnitTest
  fun name(): String => "ToolRegistry/register_and_dispatch"

  fun apply(h: TestHelper) =>
    let reg = ToolRegistry .> register(_ReadFileMockTool)
    h.assert_eq[USize](1, reg.specs().size())

    // Valid tool call
    let ok_call = ToolCall("call_1", "read_file", """{"path":"main.pony"}""")
    let ok_res = reg.dispatch(ok_call)
    h.assert_false(ok_res.is_error)
    h.assert_eq[String]("call_1", ok_res.call_id)
    h.assert_eq[String]("contents of main.pony", ok_res.output)

    // Unknown tool call
    let bad_call = ToolCall("call_2", "delete_all", "{}")
    let bad_res = reg.dispatch(bad_call)
    h.assert_true(bad_res.is_error)
    h.assert_true(bad_res.output.contains("Unknown tool"))

class \nodoc\ iso _TestOpenAIToolCodec is UnitTest
  fun name(): String => "OpenAIToolCodec/schema_and_extraction"

  fun apply(h: TestHelper) ? =>
    let reg = ToolRegistry .> register(_ReadFileMockTool)
    let tools = OpenAIToolCodec.tools_json(reg.specs())
    let parsed = JSONParser.parse(JSONPrinter.print(tools)) as JSONValue
    h.assert_eq[String]("function", JSONNav(parsed)(0)("type").as_string()?)
    h.assert_eq[String]("read_file", JSONNav(parsed)(0)("function")("name").as_string()?)

    let raw_resp =
      """
      {"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"call_abc","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"foo.pony\"}"}}]}}]}
      """
    let calls = OpenAIToolCodec.extract_calls(raw_resp)
    h.assert_eq[USize](1, calls.size())
    h.assert_eq[String]("call_abc", calls(0)?.id)
    h.assert_eq[String]("read_file", calls(0)?.name)

    let res = reg.dispatch(calls(0)?)
    let msg_parsed = JSONParser.parse(JSONPrinter.print(OpenAIToolCodec.result_message_json(res))) as JSONValue
    h.assert_eq[String]("tool", JSONNav(msg_parsed)("role").as_string()?)
    h.assert_eq[String]("call_abc", JSONNav(msg_parsed)("tool_call_id").as_string()?)
    h.assert_eq[String]("contents of foo.pony", JSONNav(msg_parsed)("content").as_string()?)

class \nodoc\ iso _TestAnthropicToolCodec is UnitTest
  fun name(): String => "AnthropicToolCodec/schema_and_extraction"

  fun apply(h: TestHelper) ? =>
    let reg = ToolRegistry .> register(_ReadFileMockTool)
    let tools = AnthropicToolCodec.tools_json(reg.specs())
    let parsed = JSONParser.parse(JSONPrinter.print(tools)) as JSONValue
    h.assert_eq[String]("read_file", JSONNav(parsed)(0)("name").as_string()?)
    h.assert_eq[String]("object", JSONNav(parsed)(0)("input_schema")("type").as_string()?)

    let raw_resp =
      """
      {"content":[{"type":"text","text":"Let me read that."},{"type":"tool_use","id":"toolu_01","name":"read_file","input":{"path":"bar.pony"}}]}
      """
    let calls = AnthropicToolCodec.extract_calls(raw_resp)
    h.assert_eq[USize](1, calls.size())
    h.assert_eq[String]("toolu_01", calls(0)?.id)

    let res = reg.dispatch(calls(0)?)
    let block_parsed = JSONParser.parse(JSONPrinter.print(AnthropicToolCodec.result_block_json(res))) as JSONValue
    h.assert_eq[String]("tool_result", JSONNav(block_parsed)("type").as_string()?)
    h.assert_eq[String]("toolu_01", JSONNav(block_parsed)("tool_use_id").as_string()?)
    h.assert_eq[String]("contents of bar.pony", JSONNav(block_parsed)("content").as_string()?)

class \nodoc\ iso _TestGeminiToolCodec is UnitTest
  fun name(): String => "GeminiToolCodec/schema_and_extraction"

  fun apply(h: TestHelper) ? =>
    let reg = ToolRegistry .> register(_ReadFileMockTool)
    let tools = GeminiToolCodec.tools_json(reg.specs())
    let parsed = JSONParser.parse(JSONPrinter.print(tools)) as JSONValue
    h.assert_eq[String](
      "read_file",
      JSONNav(parsed)(0)("functionDeclarations")(0)("name").as_string()?
    )

    let raw_resp =
      """
      {"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"read_file","args":{"path":"baz.pony"}}}]}}]}
      """
    let calls = GeminiToolCodec.extract_calls(raw_resp)
    h.assert_eq[USize](1, calls.size())
    h.assert_eq[String]("read_file", calls(0)?.name)

    let res = reg.dispatch(calls(0)?)
    let part_parsed = JSONParser.parse(JSONPrinter.print(GeminiToolCodec.result_part_json(res))) as JSONValue
    h.assert_eq[String](
      "read_file",
      JSONNav(part_parsed)("functionResponse")("name").as_string()?
    )
    h.assert_eq[String](
      "contents of baz.pony",
      JSONNav(part_parsed)("functionResponse")("response")("result").as_string()?
    )
