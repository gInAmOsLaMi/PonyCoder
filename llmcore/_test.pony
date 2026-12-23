use "collections"
use "pony_test"

// Entry point when compiling the package directly to run tests
actor \nodoc\ Main is TestList
  new create(env: Env) =>
    PonyTest(env, this)

  new make() =>
    None

  fun tag tests(test: PonyTest) =>
    test(_TestUnconfiguredError)
    test(_TestDynamicReconfiguration)
    test(_TestCustomDriverPlugin)
    test(_TestOpenAIDriver)
    test(_TestOpenAIDriverLocalAndSlash)
    test(_TestOpenAIDriverSpecialChars)
    test(_TestOpenAIDriverInvalidResponses)
    test(_TestAnthropicDriver)
    test(_TestAnthropicDriverEdgeCases)
    test(_TestGeminiDriver)
    test(_TestGeminiDriverEdgeCases)
    test(_TestOllamaDriver)
    test(_TestOllamaDriverEdgeCases)
    test(_TestLLMClientEndToEnd)
    test(_TestLLMClientHTTPError)
    test(_TestLLMClientConnectionRefused)
    test(_TestLLMClientSSEStream)
    test(_TestDriversStreamParsing)
    test(_TestMultiTurnChatDrivers)
    test(_TestLLMClientRawChatTools)
    test(_TestLLMClientStreamRawChat)
    test(_TestLLMClientRetryBackoff)
    test(_TestLLMClientCancelToken)
    test(_TestResponseMetadataParser)
    
// Mock custom driver used solely for unit testing
primitive _MockDriver is LLMDriver
  fun endpoint(base_url: String, model: String): String =>
    base_url + "/v1/" + model

  fun headers(api_key: String): Map[String, String] val =>
    recover val
      let h = Map[String, String]
      h("X-Test-Key") = api_key
      h
    end

  fun payload(model: String, input: String): String =>
    model + ":" + input

  fun extract_output(raw_response: String): String =>
    raw_response

// Test 1: Ensure `resolve()` errors when required fields or driver are missing
class \nodoc\ iso _TestUnconfiguredError is UnitTest
  fun name(): String => "LLMConfig/unconfigured_errors"

  fun apply(h: TestHelper) =>
    let cfg = LLMConfig

    // Should fail when completely empty
    h.assert_error({() ? => cfg.resolve()? })

    // Should still fail if driver is missing
    cfg.base_url("https://example.com").model("test-model")
    h.assert_error({() ? => cfg.resolve()? })

// Test 2: Ensure settings can be mutated and swapped at any time
class \nodoc\ iso _TestDynamicReconfiguration is UnitTest
  fun name(): String => "LLMConfig/dynamic_reconfiguration"

  fun apply(h: TestHelper) ? =>
    let cfg = LLMConfig

    // First configuration
    cfg.base_url("https://first.local")
      .api_key("key-1")
      .model("model-a")
      .driver(_MockDriver)

    let snap1 = cfg.resolve()?
    h.assert_eq[String]("https://first.local", snap1.base_url)
    h.assert_eq[String]("key-1", snap1.api_key)
    h.assert_eq[String]("model-a", snap1.model)

    // Reconfigure at runtime
    cfg.base_url("https://second.local")
      .api_key("key-2")
      .model("model-b")

    let snap2 = cfg.resolve()?
    h.assert_eq[String]("https://second.local", snap2.base_url)
    h.assert_eq[String]("key-2", snap2.api_key)
    h.assert_eq[String]("model-b", snap2.model)

// Test 3: Verify plugged-in custom driver delegates formatting properly
class \nodoc\ iso _TestCustomDriverPlugin is UnitTest
  fun name(): String => "LLMConfig/custom_driver_plugin"

  fun apply(h: TestHelper) ? =>
    let cfg = LLMConfig
      .base_url("https://api.test")
      .api_key("secret")
      .model("custom-7b")
      .driver(_MockDriver)

    let profile = cfg.resolve()?
    h.assert_eq[String](
      "https://api.test",
      profile.driver.endpoint(profile.base_url, profile.model)
    )
    h.assert_eq[String](
      "custom-7b:hello",
      profile.driver.payload(profile.model, "hello")
    )
    h.assert_eq[String](
      "secret",
      profile.driver.headers(profile.api_key)("X-Test-Key")?
    )
    h.assert_eq[String](
      "raw-response",
      profile.driver.extract_output("raw-response")
    )
