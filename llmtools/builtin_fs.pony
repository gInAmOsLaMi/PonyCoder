use "collections"
use "files"
use "json"

primitive _WorkspacePath
  """
  Safely resolves relative paths inside a workspace root directory.
  """
  fun resolve(root: FilePath, rel_path: String): FilePath ? =>
    if (rel_path.size() == 0) or rel_path.at("/", 0) or rel_path.contains("..") then
      error
    end
    root.join(rel_path)?

class val ReadFileTool is ToolExecutor
  """
  Reads UTF-8 text contents of a file inside the configured workspace directory.
  """
  let _root: FilePath

  new val create(workspace_root: FilePath) =>
    """
    Create a `read_file` tool scoped to `workspace_root`.
    """
    _root = workspace_root

  fun spec(): ToolSpec =>
    """
    Return the `read_file` schema specification.
    """
    ToolSpec(
      "read_file",
      "Read the text contents of a file relative to the workspace root.",
      [
        ToolParam("path", "string", "Relative path to the file (e.g. 'src/main.pony')", true)
        ToolParam("start_line", "integer", "Optional 1-based starting line number", false)
        ToolParam("end_line", "integer", "Optional 1-based inclusive ending line number", false)
      ]
    )

  fun execute(call: ToolCall): ToolResult =>
    """
    Read the requested file (optionally sliced by line range).
    """
    try
      let args = call.parse_args()?
      let nav = JSONNav(args)
      let rel_path = nav("path").as_string()?
      let fp = _WorkspacePath.resolve(_root, rel_path)?

      let start_line: USize =
        try
          let s = nav("start_line").as_i64()?
          if s > 0 then USize.from[I64](s) else 1 end
        else
          1
        end

      let end_line: USize =
        try
          let e = nav("end_line").as_i64()?
          if e > 0 then USize.from[I64](e) else USize.max_value() end
        else
          USize.max_value()
        end

      match OpenFile(fp)
      | let file: File =>
        let out = recover iso String end
        var line_num: USize = 1
        for line in file.lines() do
          if (line_num >= start_line) and (line_num <= end_line) then
            out.append(consume line)
            out.append("\n")
          end
          if line_num > end_line then break end
          line_num = line_num + 1
        end
        file.dispose()
        ToolResult(call.id, call.name, consume out)
      else
        ToolResult(call.id, call.name, "Failed to open file: " + rel_path, true)
      end
    else
      ToolResult(call.id, call.name, "Invalid path or missing 'path' argument", true)
    end

class val WriteFileTool is ToolExecutor
  """
  Creates or overwrites a file inside the workspace directory with new text content.
  """
  let _root: FilePath

  new val create(workspace_root: FilePath) =>
    """
    Create a `write_file` tool scoped to `workspace_root`.
    """
    _root = workspace_root

  fun spec(): ToolSpec =>
    """
    Return the `write_file` schema specification (requires approval).
    """
    ToolSpec(
      "write_file",
      "Create or overwrite a file relative to the workspace root with the given content.",
      [
        ToolParam("path", "string", "Relative path to the file to write", true)
        ToolParam("content", "string", "Full file contents to write", true)
      ],
      true
    )

  fun execute(call: ToolCall): ToolResult =>
    """
    Write `content` to `path`, creating parent directories if needed.
    """
    try
      let args = call.parse_args()?
      let nav = JSONNav(args)
      let rel_path = nav("path").as_string()?
      let content = nav("content").as_string()?
      let fp = _WorkspacePath.resolve(_root, rel_path)?

      // Ensure parent directory exists
      try
        let slash = rel_path.rfind("/")?
        let parent_rel = rel_path.trim(0, USize.from[ISize](slash))
        let parent_fp = _WorkspacePath.resolve(_root, parent_rel)?
        parent_fp.mkdir()
      end

      match CreateFile(fp)
      | let file: File =>
        file.set_length(0)
        file.write(content)
        file.dispose()
        ToolResult(call.id, call.name, "Wrote " + content.size().string() + " bytes to " + rel_path)
      else
        ToolResult(call.id, call.name, "Failed to create or write file: " + rel_path, true)
      end
    else
      ToolResult(call.id, call.name, "Invalid path or missing 'path'/'content' arguments", true)
    end

class val EditFileTool is ToolExecutor
  """
  Performs an exact search-and-replace edit on an existing file in the workspace.
  """
  let _root: FilePath

  new val create(workspace_root: FilePath) =>
    """
    Create an `edit_file` tool scoped to `workspace_root`.
    """
    _root = workspace_root

  fun spec(): ToolSpec =>
    """
    Return the `edit_file` schema specification (requires approval).
    """
    ToolSpec(
      "edit_file",
      "Replace an exact target text block inside an existing file with new text.",
      [
        ToolParam("path", "string", "Relative path to the file to edit", true)
        ToolParam("old_text", "string", "Exact existing text block to replace", true)
        ToolParam("new_text", "string", "Replacement text block", true)
      ],
      true
    )

  fun execute(call: ToolCall): ToolResult =>
    """
    Find `old_text` in `path` and replace its first occurrence with `new_text`.
    """
    try
      let args = call.parse_args()?
      let nav = JSONNav(args)
      let rel_path = nav("path").as_string()?
      let old_text = nav("old_text").as_string()?
      let new_text = nav("new_text").as_string()?
      if old_text.size() == 0 then
        return ToolResult(call.id, call.name, "'old_text' must not be empty", true)
      end

      let fp = _WorkspacePath.resolve(_root, rel_path)?
      let original: String val =
        match OpenFile(fp)
        | let f: File =>
          let s = f.read_string(f.size())
          f.dispose()
          consume s
        else
          return ToolResult(call.id, call.name, "Failed to open file: " + rel_path, true)
        end

      let idx =
        try
          original.find(old_text)?
        else
          return ToolResult(call.id, call.name, "Target 'old_text' not found in " + rel_path, true)
        end

      let u_idx = USize.from[ISize](idx)
      let updated = recover iso String(original.size() + new_text.size()) end
      updated.append(original.trim(0, u_idx))
      updated.append(new_text)
      updated.append(original.trim(u_idx + old_text.size()))

      match CreateFile(fp)
      | let wf: File =>
        wf.set_length(0)
        wf.write(consume updated)
        wf.dispose()
        ToolResult(call.id, call.name, "Successfully edited " + rel_path)
      else
        ToolResult(call.id, call.name, "Failed to write updated file: " + rel_path, true)
      end
    else
      ToolResult(call.id, call.name, "Invalid arguments for edit_file", true)
    end

class val ListDirTool is ToolExecutor
  """
  Lists files and subdirectories inside a workspace directory.
  """
  let _root: FilePath

  new val create(workspace_root: FilePath) =>
    """
    Create a `list_dir` tool scoped to `workspace_root`.
    """
    _root = workspace_root

  fun spec(): ToolSpec =>
    """
    Return the `list_dir` schema specification.
    """
    ToolSpec(
      "list_dir",
      "List files and subdirectories in a directory relative to the workspace root.",
      [
        ToolParam("path", "string", "Relative directory path (use '.' for workspace root)", false)
      ]
    )

  fun execute(call: ToolCall): ToolResult =>
    """
    Enumerate entries inside `path` (or workspace root if omitted).
    """
    try
      let rel_path: String =
        try
          let args = call.parse_args()?
          let p = JSONNav(args)("path").as_string()?
          if p.size() == 0 then "." else p end
        else
          "."
        end

      let target_fp =
        if rel_path == "." then
          _root
        else
          _WorkspacePath.resolve(_root, rel_path)?
        end

      let dir = Directory(target_fp)?
      let entries: Array[String] val = dir.entries()?
      let out = recover iso String end
      for entry in entries.values() do
        if (entry != ".") and (entry != "..") then
          out.append(entry)
          try
            let child = target_fp.join(entry)?
            if FileInfo(child)?.directory then
              out.append("/")
            end
          end
          out.append("\n")
        end
      end
      ToolResult(call.id, call.name, consume out)
    else
      ToolResult(call.id, call.name, "Failed to list directory", true)
    end

primitive BuiltinCodingTools
  """
  Helper to register all standard workspace filesystem tools into a `ToolRegistry`.
  """
  fun register_all(registry: ToolRegistry, workspace_root: FilePath): ToolRegistry =>
    """
    Register `read_file`, `write_file`, `edit_file`, and `list_dir` scoped to `workspace_root`.
    """
    registry
      .> register(ReadFileTool(workspace_root))
      .> register(WriteFileTool(workspace_root))
      .> register(EditFileTool(workspace_root))
      .> register(ListDirTool(workspace_root))
      .> register(SearchFilesTool(workspace_root))
