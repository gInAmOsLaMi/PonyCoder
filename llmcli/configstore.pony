use "collections"
use "files"
use "json"

class val StoredCLIConfig
  """
  Persistent CLI configuration loaded from `.ponycoder.json` or `~/.ponycoder.json`.
  """
  let provider: String
  let model: String
  let base_url: String
  let api_key: String
  let auto_approve: Bool

  new val create(
    provider': String = "",
    model': String = "",
    base_url': String = "",
    api_key': String = "",
    auto_approve': Bool = false)
  =>
    provider = provider'
    model = model'
    base_url = base_url'
    api_key = api_key'
    auto_approve = auto_approve'

primitive CLIConfigStore
  """
  Reads and writes `.ponycoder.json` (workspace) and `~/.ponycoder.json` (home) config files.
  """
  fun load(auth: AmbientAuth, workspace: FilePath, env_vars: Map[String, String] val): StoredCLIConfig =>
    """
    Merge global `~/.ponycoder.json` with local `<workspace>/.ponycoder.json` (local overrides global).
    """
    var cfg = StoredCLIConfig

    // 1. Load global ~/.ponycoder.json if HOME is set
    let home = env_vars.get_or_else("HOME", "")
    if home.size() > 0 then
      try
        let home_dir = FilePath(FileAuth(auth), home)
        let global_fp = home_dir.join(".ponycoder.json")?
        cfg = _merge_from_file(cfg, global_fp)
      end
    end

    // 2. Override with workspace .ponycoder.json if present
    try
      let local_fp = workspace.join(".ponycoder.json")?
      cfg = _merge_from_file(cfg, local_fp)
    end

    cfg

  fun save(target_file: FilePath, cfg: StoredCLIConfig): Bool =>
    """
    Serialize `cfg` as formatted JSON to `target_file`. Returns `true` on success.
    """
    let obj = JSONObject
      .update("provider", cfg.provider)
      .update("model", cfg.model)
      .update("base_url", cfg.base_url)
      .update("api_key", cfg.api_key)
      .update("auto_approve", cfg.auto_approve)

    let text: String = JSONPrinter.print(obj) + "\n"
    match CreateFile(target_file)
    | let file: File =>
      file.set_length(0)
      let ok = file.write(text)
      file.dispose()
      ok
    else
      false
    end

  fun _merge_from_file(base: StoredCLIConfig, fp: FilePath): StoredCLIConfig =>
    if not fp.exists() then return base end
    match OpenFile(fp)
    | let file: File =>
      let raw: String val = file.read_string(file.size())
      file.dispose()
      match JSONParser.parse(raw)
      | let root: JSONValue =>
        let nav = JSONNav(root)
        let p = try let s = nav("provider").as_string()?; if s.size() > 0 then s else base.provider end else base.provider end
        let m = try let s = nav("model").as_string()?; if s.size() > 0 then s else base.model end else base.model end
        let u = try let s = nav("base_url").as_string()?; if s.size() > 0 then s else base.base_url end else base.base_url end
        let k = try let s = nav("api_key").as_string()?; if s.size() > 0 then s else base.api_key end else base.api_key end
        let a = try nav("auto_approve").as_bool()? else base.auto_approve end
        StoredCLIConfig(p, m, u, k, a)
      else
        base
      end
    else
      base
    end
