use "files"

primitive ProjectContextLoader
  """
  Loads workspace-level project instructions from `PONYCODER.md` (or `AGENTS.md`)
  and appends them to the agent's base system prompt.
  """
  fun build_system_prompt(
    workspace: FilePath,
    base_prompt: String = "You are PonyCoder, an expert Pony software engineer. Use the provided tools to inspect files, make edits, and run `ponyc` or tests to verify your work before answering. For multi-step tasks, use `update_plan` to track subtasks.",
    max_bytes: USize = 16_384)
    : String
  =>
    """
    Return `base_prompt` enriched with `<workspace>/PONYCODER.md` (or `AGENTS.md`) if present.
    """
    (let filename, let content) = _read_context_file(workspace, max_bytes)
    if content.size() == 0 then
      return base_prompt
    end

    let out = recover iso String(base_prompt.size() + content.size() + 64) end
    out.append(base_prompt)
    out.append("\n\n## Project Instructions (")
    out.append(filename)
    out.append(")\n")
    out.append(content)
    consume out

  fun _read_context_file(workspace: FilePath, max_bytes: USize): (String, String) =>
    let candidates: Array[String] val = ["PONYCODER.md"; "AGENTS.md"]
    for name in candidates.values() do
      try
        let fp = workspace.join(name)?
        if fp.exists() then
          match OpenFile(fp)
          | let file: File =>
            let sz = file.size().min(max_bytes)
            let raw: String val = file.read_string(sz)
            file.dispose()
            let trimmed = raw.clone()
            trimmed.strip("\r\n ")
            let clean: String val = consume trimmed
            if clean.size() > 0 then
              return (name, clean)
            end
          end
        end
      end
    end
    ("", "")
