use "json"

primitive FinishStop
  """
  Model reached a natural stopping point.
  """
  fun string(): String => "stop"

primitive FinishToolCalls
  """
  Model stopped to invoke one or more tools.
  """
  fun string(): String => "tool_calls"

primitive FinishLength
  """
  Model output was truncated due to max_tokens / context length limit.
  """
  fun string(): String => "length"

primitive FinishUnknown
  """
  Stop reason was omitted or unrecognized.
  """
  fun string(): String => "unknown"

type FinishReason is (FinishStop | FinishToolCalls | FinishLength | FinishUnknown)

class val TokenUsage
  """
  Normalized token consumption reported by an LLM provider.
  """
  let prompt_tokens: USize
  let completion_tokens: USize
  let total_tokens: USize

  new val create(
    prompt_tokens': USize = 0,
    completion_tokens': USize = 0,
    total_tokens': USize = 0)
  =>
    """
    Create a normalized token usage record.
    """
    prompt_tokens = prompt_tokens'
    completion_tokens = completion_tokens'
    total_tokens =
      if total_tokens' > 0 then
        total_tokens'
      else
        prompt_tokens' + completion_tokens'
      end

class val ResponseMetadata
  """
  Normalized stop reason and token usage extracted from a raw provider JSON response.
  """
  let finish_reason: FinishReason
  let usage: TokenUsage

  new val create(
    finish_reason': FinishReason = FinishUnknown,
    usage': TokenUsage = TokenUsage)
  =>
    """
    Create response metadata with stop reason and token usage.
    """
    finish_reason = finish_reason'
    usage = usage'

  fun is_truncated(): Bool =>
    """
    Return `true` if the output stopped because of token limits (`FinishLength`).
    """
    match finish_reason
    | FinishLength => true
    else
      false
    end

primitive ResponseMetadataParser
  """
  Extracts normalized `ResponseMetadata` from OpenAI, Anthropic, Gemini, or Ollama JSON responses.
  """
  fun parse(raw_response: String): ResponseMetadata =>
    """
    Parse `finish_reason` and `usage` from any supported provider's JSON payload.
    """
    match JSONParser.parse(raw_response)
    | let root: JSONValue =>
      let nav = JSONNav(root)
      // 1. Detect OpenAI format (`choices[0].finish_reason`)
      try
        let reason_str = nav("choices")(0)("finish_reason").as_string()?
        let reason = _map_reason(reason_str)
        let usage = _parse_openai_usage(nav("usage"))
        return ResponseMetadata(reason, usage)
      end

      // 2. Detect Anthropic format (`stop_reason` + `usage.input_tokens`)
      try
        let reason_str = nav("stop_reason").as_string()?
        let reason = _map_reason(reason_str)
        let usage = _parse_anthropic_usage(nav("usage"))
        return ResponseMetadata(reason, usage)
      end

      // 3. Detect Gemini format (`candidates[0].finishReason` + `usageMetadata`)
      try
        let reason_str = nav("candidates")(0)("finishReason").as_string()?
        let reason = _map_reason(reason_str)
        let usage = _parse_gemini_usage(nav("usageMetadata"))
        return ResponseMetadata(reason, usage)
      end

      // 4. Detect Ollama format (`done_reason` + `prompt_eval_count` / `eval_count`)
      try
        let reason_str = nav("done_reason").as_string()?
        let reason = _map_reason(reason_str)
        let usage = _parse_ollama_usage(nav)
        return ResponseMetadata(reason, usage)
      end

      ResponseMetadata()
    else
      ResponseMetadata()
    end

  fun _map_reason(raw: String): FinishReason =>
    match raw
    | "stop" => FinishStop
    | "end_turn" => FinishStop
    | "STOP" => FinishStop
    | "tool_calls" => FinishToolCalls
    | "tool_use" => FinishToolCalls
    | "length" => FinishLength
    | "max_tokens" => FinishLength
    | "MAX_TOKENS" => FinishLength
    else
      FinishUnknown
    end

  fun _parse_openai_usage(u: JSONNav): TokenUsage =>
    let p = try USize.from[I64](u("prompt_tokens").as_i64()?) else 0 end
    let c = try USize.from[I64](u("completion_tokens").as_i64()?) else 0 end
    let t = try USize.from[I64](u("total_tokens").as_i64()?) else p + c end
    TokenUsage(p, c, t)

  fun _parse_anthropic_usage(u: JSONNav): TokenUsage =>
    let p = try USize.from[I64](u("input_tokens").as_i64()?) else 0 end
    let c = try USize.from[I64](u("output_tokens").as_i64()?) else 0 end
    TokenUsage(p, c, p + c)

  fun _parse_gemini_usage(u: JSONNav): TokenUsage =>
    let p = try USize.from[I64](u("promptTokenCount").as_i64()?) else 0 end
    let c = try USize.from[I64](u("candidatesTokenCount").as_i64()?) else 0 end
    let t = try USize.from[I64](u("totalTokenCount").as_i64()?) else p + c end
    TokenUsage(p, c, t)

  fun _parse_ollama_usage(root: JSONNav): TokenUsage =>
    let p = try USize.from[I64](root("prompt_eval_count").as_i64()?) else 0 end
    let c = try USize.from[I64](root("eval_count").as_i64()?) else 0 end
    TokenUsage(p, c, p + c)
