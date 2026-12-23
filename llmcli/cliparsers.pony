use "collections"

class val CLIOptions
  """
  Parsed command-line invocation options for `CoderCLI`.
  """
  let one_shot_prompt: (String | None)
  let auto_approve: Bool
  let workspace_dir: String
  let use_tui: Bool

  new val create(
    one_shot_prompt': (String | None) = None,
    auto_approve': Bool = false,
    workspace_dir': String = ".",
    use_tui': Bool = false)
  =>
    """
    Create parsed CLI options.
    """
    one_shot_prompt = one_shot_prompt'
    auto_approve = auto_approve'
    workspace_dir = workspace_dir'
    use_tui = use_tui'

primitive CLIArgParser
  """
  Parses `env.args` for `-p <prompt>`, `--prompt <prompt>`, `-y`/`--yes`, `--tui`, and `-C <dir>`.
  """
  fun parse(args: Array[String] val): CLIOptions =>
    """
    Parse command-line flags from `args` into an immutable `CLIOptions` struct.
    """
    var prompt: (String | None) = None
    var auto_approve: Bool = false
    var workspace: String = "."
    var use_tui: Bool = false

    var i: USize = 1
    while i < args.size() do
      try
        let arg = args(i)?
        if (arg == "-p") or (arg == "--prompt") then
          if (i + 1) < args.size() then
            prompt = args(i + 1)?
            i = i + 2
            continue
          end
        elseif arg.compare_sub("--prompt=", 9) == Equal then
          prompt = arg.trim(9)
        elseif (arg == "-y") or (arg == "--yes") then
          auto_approve = true
        elseif arg == "--tui" then
          use_tui = true
        elseif (arg == "-C") or (arg == "--dir") then
          if (i + 1) < args.size() then
            workspace = args(i + 1)?
            i = i + 2
            continue
          end
        end
      end
      i = i + 1
    end

    CLIOptions(prompt, auto_approve, workspace, use_tui)

primitive CLICommandParser
  """
  Parses raw terminal lines into normalized slash commands or user prompts.
  """
  fun parse(raw_line: String): (String, String) =>
    """
    Split a trimmed line starting with `/` into `(command, argument)`.
    If the line does not start with `/`, returns `("prompt", trimmed_line)`.
    """
    let line = raw_line.clone()
    line.strip("\r\n ")
    let clean: String val = consume line

    if not clean.at("/", 0) then
      return ("prompt", clean)
    end

    try
      let sp = clean.find(" ")?
      let u_sp = USize.from[ISize](sp)
      let cmd = clean.trim(0, u_sp)
      let arg = clean.trim(u_sp + 1).clone()
      arg.strip()
      (cmd, consume arg)
    else
      (clean, "")
    end
