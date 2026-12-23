use "json"
use "pony_test"

class \nodoc\ iso _TestToolConversationProviders is UnitTest
  fun name(): String => "ToolConversation/all_providers_roundtrip"

  fun apply(h: TestHelper) ? =>
    let reg = ToolRegistry .> register(_ReadFileMockTool)
    let specs = reg.specs()

    // 1. OpenAI roundtrip
    let oa = ToolConversation(OpenAIProviderKind)
      .add_user_message("Read foo.pony")
    let oa_resp =
      """{"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"c1","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"foo.pony\"}"}}]}}]}"""
    let oa_calls = oa.extract_calls(oa_resp)
    h.assert_eq[USize](1, oa_calls.size())
    h.assert_true(oa.record_assistant_tool_turn(oa_resp))
    oa.add_tool_results(reg.dispatch_all(oa_calls))

    let oa_msgs = JSONParser.parse(oa.messages_json_string()) as JSONValue
    h.assert_eq[String]("user", JSONNav(oa_msgs)(0)("role").as_string()?)
    h.assert_eq[String]("assistant", JSONNav(oa_msgs)(1)("role").as_string()?)
    h.assert_eq[String]("tool", JSONNav(oa_msgs)(2)("role").as_string()?)
    h.assert_eq[String]("contents of foo.pony", JSONNav(oa_msgs)(2)("content").as_string()?)

    // 2. Anthropic roundtrip
    let ant = ToolConversation(AnthropicProviderKind)
      .add_user_message("Read bar.pony")
    let ant_resp =
      """{"content":[{"type":"tool_use","id":"tu_1","name":"read_file","input":{"path":"bar.pony"}}]}"""
    let ant_calls = ant.extract_calls(ant_resp)
    h.assert_eq[USize](1, ant_calls.size())
    h.assert_true(ant.record_assistant_tool_turn(ant_resp))
    ant.add_tool_results(reg.dispatch_all(ant_calls))

    let ant_msgs = JSONParser.parse(ant.messages_json_string()) as JSONValue
    h.assert_eq[String]("assistant", JSONNav(ant_msgs)(1)("role").as_string()?)
    h.assert_eq[String]("user", JSONNav(ant_msgs)(2)("role").as_string()?)
    h.assert_eq[String]("tool_result", JSONNav(ant_msgs)(2)("content")(0)("type").as_string()?)
    h.assert_eq[String]("contents of bar.pony", JSONNav(ant_msgs)(2)("content")(0)("content").as_string()?)

    // 3. Gemini roundtrip
    let gem = ToolConversation(GeminiProviderKind)
      .add_user_message("Read baz.pony")
    let gem_resp =
      """{"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"read_file","args":{"path":"baz.pony"}}}]}}]}"""
    let gem_calls = gem.extract_calls(gem_resp)
    h.assert_eq[USize](1, gem_calls.size())
    h.assert_true(gem.record_assistant_tool_turn(gem_resp))
    gem.add_tool_results(reg.dispatch_all(gem_calls))

    let gem_msgs = JSONParser.parse(gem.messages_json_string()) as JSONValue
    h.assert_eq[String]("model", JSONNav(gem_msgs)(1)("role").as_string()?)
    h.assert_eq[String]("user", JSONNav(gem_msgs)(2)("role").as_string()?)
    h.assert_eq[String](
      "contents of baz.pony",
      JSONNav(gem_msgs)(2)("parts")(0)("functionResponse")("response")("result").as_string()?
    )
    h.assert_true(gem.tools_json_string(specs).contains("functionDeclarations"))
