use "pony_test"

class \nodoc\ iso _TestResponseMetadataParser is UnitTest
  fun name(): String => "ResponseMetadata/parse_all_providers"

  fun apply(h: TestHelper) =>
    // 1. OpenAI normal stop + usage
    let oa_raw =
      """{"choices":[{"message":{"role":"assistant","content":"Done"},"finish_reason":"stop"}],"usage":{"prompt_tokens":120,"completion_tokens":45,"total_tokens":165}}"""
    let oa_meta = ResponseMetadataParser.parse(oa_raw)
    h.assert_eq[String]("stop", oa_meta.finish_reason.string())
    h.assert_false(oa_meta.is_truncated())
    h.assert_eq[USize](120, oa_meta.usage.prompt_tokens)
    h.assert_eq[USize](45, oa_meta.usage.completion_tokens)
    h.assert_eq[USize](165, oa_meta.usage.total_tokens)

    // 2. Anthropic max_tokens truncation + usage
    let ant_raw =
      """{"content":[{"type":"text","text":"Partial..."}],"stop_reason":"max_tokens","usage":{"input_tokens":300,"output_tokens":4096}}"""
    let ant_meta = ResponseMetadataParser.parse(ant_raw)
    h.assert_eq[String]("length", ant_meta.finish_reason.string())
    h.assert_true(ant_meta.is_truncated())
    h.assert_eq[USize](300, ant_meta.usage.prompt_tokens)
    h.assert_eq[USize](4096, ant_meta.usage.completion_tokens)

    // 3. Gemini tool_calls / STOP + usageMetadata
    let gem_raw =
      """{"candidates":[{"content":{"role":"model","parts":[{"text":"Hi"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":50,"candidatesTokenCount":12,"totalTokenCount":62}}"""
    let gem_meta = ResponseMetadataParser.parse(gem_raw)
    h.assert_eq[String]("stop", gem_meta.finish_reason.string())
    h.assert_eq[USize](50, gem_meta.usage.prompt_tokens)
    h.assert_eq[USize](12, gem_meta.usage.completion_tokens)
    h.assert_eq[USize](62, gem_meta.usage.total_tokens)

    // 4. Ollama done_reason + eval counts
    let oll_raw =
      """{"message":{"role":"assistant","content":"Ok"},"done_reason":"tool_calls","prompt_eval_count":80,"eval_count":20}"""
    let oll_meta = ResponseMetadataParser.parse(oll_raw)
    h.assert_eq[String]("tool_calls", oll_meta.finish_reason.string())
    h.assert_eq[USize](80, oll_meta.usage.prompt_tokens)
    h.assert_eq[USize](20, oll_meta.usage.completion_tokens)
