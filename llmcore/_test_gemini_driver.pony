use "json"
use "pony_test"

class \nodoc\ iso _TestGeminiDriver is UnitTest
  fun name(): String => "GeminiDriver/formatting_and_parsing"

  fun apply(h: TestHelper) ? =>
    let cfg = LLMConfig
      .base_url("https://googleapis.com")
      .api_key("AIza-test-key-123")
      .model("gemini-2.5-flash")
      .driver(GeminiDriver)

    let profile = cfg.resolve()?

    // Verify endpoint includes model name and :generateContent action
    h.assert_eq[String](
      "https://googleapis.com" + "/models/gemini-2.5-flash:generateContent",
      profile.driver.endpoint(profile.base_url, profile.model)
    )

    // Verify headers use x-goog-api-key instead of Authorization Bearer
    let hdrs = profile.driver.headers(profile.api_key)
    h.assert_eq[String]("application/json", hdrs("Content-Type")?)
    h.assert_eq[String]("AIza-test-key-123", hdrs("x-goog-api-key")?)
    h.assert_false(hdrs.contains("Authorization"))

    // Verify JSON payload structure (contents[0].parts[0].text)
    let body = profile.driver.payload(profile.model, "Hello \"Gemini\"")
    let parsed = JSONParser.parse(body) as JSONValue
    h.assert_eq[String](
      "user",
      JSONNav(parsed)("contents")(0)("role").as_string()?
    )
    h.assert_eq[String](
      "Hello \"Gemini\"",
      JSONNav(parsed)("contents")(0)("parts")(0)("text").as_string()?
    )

    // Verify response extraction
    let sample_resp =
      """
      {"candidates":[{"content":{"parts":[{"text":"Hello from Gemini!"}],"role":"model"},"finishReason":"STOP"}]}
      """
    h.assert_eq[String](
      "Hello from Gemini!",
      profile.driver.extract_output(sample_resp)
    )

class \nodoc\ iso _TestGeminiDriverEdgeCases is UnitTest
  fun name(): String => "GeminiDriver/edge_cases"

  fun apply(h: TestHelper) ? =>
    // Trailing slash on base_url
    h.assert_eq[String](
      "https://googleapis.com" + "/models/gemini-2.5-pro:generateContent",
      GeminiDriver.endpoint("https://googleapis.com", "gemini-2.5-pro")
    )

    // Empty API key omits x-goog-api-key
    let hdrs = GeminiDriver.headers("")
    h.assert_eq[String]("application/json", hdrs("Content-Type")?)
    h.assert_false(hdrs.contains("x-goog-api-key"))

    // Malformed JSON, safety-blocked empty candidates ""
    // and API error objects safely return ""
    h.assert_eq[String]("", GeminiDriver.extract_output("{bad json"))
    h.assert_eq[String]("", GeminiDriver.extract_output("{\"candidates\":[]}"))
    h.assert_eq[String](
      "",
      GeminiDriver.extract_output("{\"error\":{\"code\":400,\"message\":\"API key not valid.\",\"status\":\"INVALID_ARGUMENT\"}}")
    )
