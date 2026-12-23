use "collections"
use "files"
use "json"

class val SearchFilesTool is ToolExecutor
  """
  Recursively searches workspace files by substring or `*` wildcard pattern and returns `file:line: match` lines.
  """
  let _root: FilePath

  new val create(workspace_root: FilePath) =>
    """
    Create a `search_files` tool scoped to `workspace_root`.
    """
    _root = workspace_root

  fun spec(): ToolSpec =>
    """
    Return the `search_files` schema specification.
    """
    ToolSpec(
      "search_files",
      "Search across workspace files for a text substring or '*' wildcard pattern and return 'path:line: content' matches.",
      [
        ToolParam("query", "string", "Substring or '*' wildcard pattern to search for (e.g. 'actor *Main' or 'complete_raw_chat')", true)
        ToolParam("path", "string", "Optional relative subdirectory to restrict search (default '.')", false)
        ToolParam("case_sensitive", "boolean", "Match exact letter case (default true)", false)
        ToolParam("max_results", "integer", "Maximum matching lines to return (default 50)", false)
      ]
    )

  fun execute(call: ToolCall): ToolResult =>
    """
    Walk the workspace directory and collect matching lines up to `max_results`.
    """
    let args =
      try
        call.parse_args()?
      else
        return ToolResult(call.id, call.name, "Invalid JSON arguments for search_files", true)
      end

    let nav = JSONNav(args)
    let raw_query =
      try
        nav("query").as_string()?
      else
        return ToolResult(call.id, call.name, "Missing required 'query' argument", true)
      end

    if raw_query.size() == 0 then
      return ToolResult(call.id, call.name, "'query' must not be empty", true)
    end

    let rel_dir: String =
      try
        let p = nav("path").as_string()?
        if p.size() == 0 then "." else p end
      else
        "."
      end

    let case_sensitive: Bool =
      try
        nav("case_sensitive").as_bool()?
      else
        true
      end

    let max_results: USize =
      try
        let m = nav("max_results").as_i64()?
        if m > 0 then USize.from[I64](m) else 50 end
      else
        50
      end

    let start_fp =
      if rel_dir == "." then
        _root
      else
        try
          _WorkspacePath.resolve(_root, rel_dir)?
        else
          return ToolResult(call.id, call.name, "Invalid search path: " + rel_dir, true)
        end
      end

    let norm_query: String val =
      if case_sensitive then
        raw_query
      else
        raw_query.lower()
      end

    let parts: Array[String] val = norm_query.split("*")

    let out = String
    var count: USize = 0
    let prefix = if rel_dir == "." then "" else rel_dir end
    count = _walk_dir(start_fp, prefix, norm_query, parts, case_sensitive, max_results, count, out)

    if count == 0 then
      ToolResult(call.id, call.name, "No matches found for: " + raw_query)
    else
      if count >= max_results then
        out.append("\n[Truncated at " + max_results.string() + " matches]")
      end
      ToolResult(call.id, call.name, out.clone())
    end

  fun _walk_dir(
    dir_fp: FilePath,
    rel_prefix: String,
    norm_query: String,
    parts: Array[String] val,
    case_sensitive: Bool,
    max_results: USize,
    current_count: USize,
    out: String ref)
    : USize
  =>
    if current_count >= max_results then return current_count end
    var count = current_count

    let entries: Array[String] val =
      try
        let dir = Directory(dir_fp)?
        dir.entries()?
      else
        return count
      end

    for entry in entries.values() do
      if count >= max_results then break end
      if (entry == ".") or (entry == "..") or _should_skip(entry) then
        continue
      end

      let child_rel =
        if rel_prefix.size() == 0 then
          entry
        else
          rel_prefix + "/" + entry
        end

      try
        let child_fp = dir_fp.join(entry)?
        let info = FileInfo(child_fp)?
        if info.directory then
          count = _walk_dir(child_fp, child_rel, norm_query, parts, case_sensitive, max_results, count, out)
        elseif info.file then
          count = _search_file(child_fp, child_rel, norm_query, parts, case_sensitive, max_results, count, out)
        end
      end
    end
    count

  fun _search_file(
    file_fp: FilePath,
    rel_path: String,
    norm_query: String,
    parts: Array[String] val,
    case_sensitive: Bool,
    max_results: USize,
    current_count: USize,
    out: String ref)
    : USize
  =>
    var count = current_count
    match OpenFile(file_fp)
    | let file: File =>
      var line_num: USize = 1
      for raw_line in file.lines() do
        if count >= max_results then break end
        let line: String val = consume raw_line
        let candidate: String val =
          if case_sensitive then
            line
          else
            line.lower()
          end

        if _matches(candidate, norm_query, parts) then
          out.append(rel_path)
          out.append(":")
          out.append(line_num.string())
          out.append(": ")
          out.append(line)
          out.append("\n")
          count = count + 1
        end
        line_num = line_num + 1
      end
      file.dispose()
    end
    count

  fun _matches(candidate: String, norm_query: String, parts: Array[String] val): Bool =>
    if parts.size() <= 1 then
      return candidate.contains(norm_query)
    end
    var search_from: ISize = 0
    for seg in parts.values() do
      if seg.size() == 0 then continue end
      try
        let found = candidate.find(seg, search_from)?
        search_from = found + ISize.from[USize](seg.size())
      else
        return false
      end
    end
    true

  fun _should_skip(name: String): Bool =>
    (name == ".git") or (name == "build") or (name == "node_modules") or (name == ".corral")
