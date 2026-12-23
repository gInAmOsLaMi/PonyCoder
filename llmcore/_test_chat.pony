use "json"
use "pony_test"

class \nodoc\ iso _TestMultiTurnChatDrivers is UnitTest
  fun name(): String => "ChatDrivers/multi_turn_serialization"

  fun apply(h: TestHelper) ? =>
    let history = ChatHistory("You are a Pony expert.")
      .user("What is an actor?")
      .assistant("An actor is an independent unit of execution.")
      .user("Show an example.")
    let msgs = history.snapshot()
    h.assert_eq[USize](4, msgs.size())

    // 1. OpenAI: preserves system, user, assistant in messages[]
    let oa_json = OpenAIDriver.chat_payload("gpt-5.4", msgs)
    let oa_parsed = JSONParser.parse(oa_json) as JSONValue
    h.assert_eq[String]("system", JSONNav(oa_parsed)("messages")(0)("role").as_string()?)
    h.assert_eq[String]("You are a Pony expert.", JSONNav(oa_parsed)("messages")(0)("content").as_string()?)
    h.assert_eq[String]("assistant", JSONNav(oa_parsed)("messages")(2)("role").as_string()?)
    h.assert_eq[String]("Show an example.", JSONNav(oa_parsed)("messages")(3)("content").as_string()?)

    // 2. Anthropic: hoists RoleSystem to top-level "system" and keeps 3 turns in messages[]
    let ant_json = AnthropicDriver.chat_payload("claude-sonnet-4-6", msgs)
    let ant_parsed = JSONParser.parse(ant_json) as JSONValue
    h.assert_eq[String]("You are a Pony expert.", JSONNav(ant_parsed)("system").as_string()?)
    h.assert_eq[String]("user", JSONNav(ant_parsed)("messages")(0)("role").as_string()?)
    h.assert_eq[String]("assistant", JSONNav(ant_parsed)("messages")(1)("role").as_string()?)
    h.assert_eq[String]("Show an example.", JSONNav(ant_parsed)("messages")(2)("content").as_string()?)

    // 3. Gemini: hoists RoleSystem to systemInstruction and maps RoleAssistant -> "model"
    let gem_json = GeminiDriver.chat_payload("gemini-2.5-pro", msgs)
    let gem_parsed = JSONParser.parse(gem_json) as JSONValue
    h.assert_eq[String](
      "You are a Pony expert.",
      JSONNav(gem_parsed)("systemInstruction")("parts")(0)("text").as_string()?
    )
    h.assert_eq[String]("user", JSONNav(gem_parsed)("contents")(0)("role").as_string()?)
    h.assert_eq[String]("model", JSONNav(gem_parsed)("contents")(1)("role").as_string()?)
    h.assert_eq[String]("Show an example.", JSONNav(gem_parsed)("contents")(2)("parts")(0)("text").as_string()?)

    // 4. Ollama: keeps all 4 messages and sets stream: false
    let oll_json = OllamaDriver.chat_payload("llama3.3", msgs)
    let oll_parsed = JSONParser.parse(oll_json) as JSONValue
    h.assert_false(JSONNav(oll_parsed)("stream").as_bool()?)
    h.assert_eq[String]("system", JSONNav(oll_parsed)("messages")(0)("role").as_string()?)
    h.assert_eq[String]("Show an example.", JSONNav(oll_parsed)("messages")(3)("content").as_string()?)
