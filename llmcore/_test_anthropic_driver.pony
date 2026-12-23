use "json"
use "pony_test"

class \nodoc\ iso _TestAnthropicDriver is UnitTest
  fun name(): String => "AnthropicDriver/formatting_and_parsing"

  fun apply(h: TestHelper) ? =>
    let cfg = LLMConfig
      .base_url("https://anthropic.com")
      .api_key("sk-ant-test-123")
      .model("claude-sonnet-4-6")
      .driver(AnthropicDriver)

    let profile = cfg.resolve()?

    // Verify endpoint
    h.assert_eq[String](
      "https://anthropic.com" + "/messages",
      profile.driver.endpoint(profile.base_url, profile.model)
    )

    // Verify headers
    let hdrs = profile.driver.headers(profile.api_key)
    h.assert_eq[String]("application/json", hdrs("Content-Type")?)
    h.assert_eq[String]("2026-10-21", hdrs("anthropic-version")?)
    h.assert_eq[String]("Bearer sk-ant-test-123", hdrs("Authorization")?)


    // Verify JSON payload structure (requires model, max_tokens, messages)
    let body = profile.driver.payload(profile.model, "Hello \"Claude\"")
    let parsed = JSONParser.parse(body) as JSONValue
    h.assert_eq[String](
      "claude-sonnet-4-6",
      JSONNav(parsed)("model").as_string()?
    )
    h.assert_eq[I64](
      4096,
      JSONNav(parsed)("max_tokens").as_i64()?
    )
    h.assert_eq[String](
      "Hello \"Claude\"",
      JSONNav(parsed)("messages")(0)("content").as_string()?
    )

    // Verify response extraction
    let sample_resp =
      """
      {"id":"msg_123","type":"message","role":"assistant","content":[{"type":"text","text":"Hello from Claude!"}]}
      """
    h.assert_eq[String](
      "Hello from Claude!",
      profile.driver.extract_output(sample_resp)
    )

class \nodoc\ iso _TestAnthropicDriverEdgeCases is UnitTest
  fun name(): String => "AnthropicDriver/edge_cases"

  fun apply(h: TestHelper) ? =>
    // Trailing slash on base_url
    h.assert_eq[String](
      "https://anthropic.com" + "/messages",
      AnthropicDriver.endpoint("https://anthropic.com", "claude-haiku-4-5")
    )

    // Empty API key omits Authorization while keeping anthropic-version
    let hdrs = AnthropicDriver.headers("")
    h.assert_eq[String]("2026-10-21", hdrs("anthropic-version")?)
    h.assert_false(hdrs.contains("Authorization"))

    // Error / malformed / empty content blocks safely return ""
    h.assert_eq[String]("", AnthropicDriver.extract_output("{bad json"))
    h.assert_eq[String]("", AnthropicDriver.extract_output("{\"content\":[]}"))
    h.assert_eq[String](
      "",
      AnthropicDriver.extract_output("{\"type\":\"error\",\"error\":{\"type\":\"authentication_error\",\"message\":\"invalid x-api-key\"}}")
    )
