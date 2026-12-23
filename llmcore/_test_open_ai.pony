use "json"
use "pony_test"

class \nodoc\ iso _TestOpenAIDriver is UnitTest
  fun name(): String => "OpenAIDriver/formatting_and_parsing"

  fun apply(h: TestHelper) ? =>
    let cfg = LLMConfig
      .base_url("https://openai.com")
      .api_key("sk-test-123")
      .model("gpt-4o-mini")
      .driver(OpenAIDriver)

    let profile = cfg.resolve()?

    // Verify endpoint
    h.assert_eq[String](
      "https://openai.com" + "/chat/completions",
      profile.driver.endpoint(profile.base_url, profile.model)
    )

    // Verify headers
    let hdrs = profile.driver.headers(profile.api_key)
    h.assert_eq[String]("application/json", hdrs("Content-Type")?)
    h.assert_eq[String]("Bearer sk-test-123", hdrs("Authorization")?)

    // Verify JSON payload structure
    let body = profile.driver.payload(profile.model, "Hello \"world\"")
    let parsed = JSONParser.parse(body) as JSONValue
    h.assert_eq[String](
      "gpt-4o-mini",
      JSONNav(parsed)("model").as_string()?
    )
    h.assert_eq[String](
      "Hello \"world\"",
      JSONNav(parsed)("messages")(0)("content").as_string()?
    )

    // Verify response extraction
    let sample_resp =
      """
      {"choices":[{"message":{"role":"assistant","content":"Hi there!"}}]}
      """
    h.assert_eq[String](
      "Hi there!",
      profile.driver.extract_output(sample_resp)
    )

// Edge Case 1: Trailing slash on base_url & empty API key (local Ollama/vLLM)
class \nodoc\ iso _TestOpenAIDriverLocalAndSlash is UnitTest
  fun name(): String => "OpenAIDriver/local_no_auth_and_trailing_slash"

  fun apply(h: TestHelper) ? =>
    // Base URL with trailing slash should not produce double slashes
    h.assert_eq[String](
      "http://localhost:11434/v1/chat/completions",
      OpenAIDriver.endpoint("http://localhost:11434/v1/", "llama3.2")
    )

    // Empty API key should omit the Authorization header cleanly
    let hdrs = OpenAIDriver.headers("")
    h.assert_eq[String]("application/json", hdrs("Content-Type")?)
    h.assert_false(hdrs.contains("Authorization"))

// Edge Case 2: Special characters, newlines, quotes, and Unicode in prompt
class \nodoc\ iso _TestOpenAIDriverSpecialChars is UnitTest
  fun name(): String => "OpenAIDriver/special_characters_escaping"

  fun apply(h: TestHelper) ? =>
    let tricky_input = "Line 1\nLine 2\t\"quoted\" \\backslash\\ 🚀"
    let body = OpenAIDriver.payload("gpt-4o", tricky_input)

    // Round-trip parse to guarantee valid JSON and intact content
    let parsed = JSONParser.parse(body) as JSONValue
    h.assert_eq[String](
      tricky_input,
      JSONNav(parsed)("messages")(0)("content").as_string()?
    )

// Edge Case 3: Malformed JSON, empty choices, and API error objects
class \nodoc\ iso _TestOpenAIDriverInvalidResponses is UnitTest
  fun name(): String => "OpenAIDriver/invalid_and_error_responses"

  fun apply(h: TestHelper) =>
    // Broken JSON should safely return ""
    h.assert_eq[String]("", OpenAIDriver.extract_output("{not valid json"))

    // Empty response string
    h.assert_eq[String]("", OpenAIDriver.extract_output(""))

    // Empty choices array
    h.assert_eq[String]("", OpenAIDriver.extract_output("{\"choices\":[]}"))

    // OpenAI API error payload (e.g., invalid_api_key or rate_limit_exceeded)
    let api_error =
      """
      {"error":{"message":"Incorrect API key provided","type":"invalid_request_error"}}
      """
    h.assert_eq[String]("", OpenAIDriver.extract_output(api_error))
