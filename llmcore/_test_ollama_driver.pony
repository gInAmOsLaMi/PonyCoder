use "json"
use "pony_test"

class \nodoc\ iso _TestOllamaDriver is UnitTest
  fun name(): String => "OllamaDriver/formatting_and_parsing"

  fun apply(h: TestHelper) ? =>
    let cfg = LLMConfig
      .base_url("http://localhost:11434")
      .api_key("")
      .model("llama3.2")
      .driver(OllamaDriver)

    let profile = cfg.resolve()?

    // Verify native /api/chat endpoint
    h.assert_eq[String](
      "http://localhost:11434/api/chat",
      profile.driver.endpoint(profile.base_url, profile.model)
    )

    // Verify headers omit Authorization when api_key is empty
    let hdrs = profile.driver.headers(profile.api_key)
    h.assert_eq[String]("application/json", hdrs("Content-Type")?)
    h.assert_false(hdrs.contains("Authorization"))

    // Verify JSON payload includes stream: false and user message
    let body = profile.driver.payload(profile.model, "Hello Ollama")
    let parsed = JSONParser.parse(body) as JSONValue
    h.assert_eq[String]("llama3.2", JSONNav(parsed)("model").as_string()?)
    h.assert_false(JSONNav(parsed)("stream").as_bool()?)
    h.assert_eq[String](
      "Hello Ollama",
      JSONNav(parsed)("messages")(0)("content").as_string()?
    )

    // Verify native Ollama response extraction (message.content)
    let sample_resp =
      """
      {"model":"llama3.2","message":{"role":"assistant","content":"Local response!"},"done":true}
      """
    h.assert_eq[String](
      "Local response!",
      profile.driver.extract_output(sample_resp)
    )

class \nodoc\ iso _TestOllamaDriverEdgeCases is UnitTest
  fun name(): String => "OllamaDriver/edge_cases"

  fun apply(h: TestHelper) ? =>
    // Trailing slash on base_url
    h.assert_eq[String](
      "http://localhost:11434/api/chat",
      OllamaDriver.endpoint("http://localhost:11434/", "qwen2.5-coder")
    )

    // Optional Bearer token when Ollama is behind an auth proxy
    let hdrs = OllamaDriver.headers("proxy-secret")
    h.assert_eq[String]("Bearer proxy-secret", hdrs("Authorization")?)

    // Malformed JSON or Ollama error response safely returns ""
    h.assert_eq[String]("", OllamaDriver.extract_output("{bad json"))
    h.assert_eq[String](
      "",
      OllamaDriver.extract_output("{\"error\":\"model 'unknown' not found\"}")
    )
