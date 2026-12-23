class _CLIInputNotify is InputNotify
  """
  Buffers raw `env.input` byte chunks and dispatches complete lines to `CoderCLI`.
  """
  let _cli: CoderCLI
  var _buf: String iso = recover iso String end

  new create(cli: CoderCLI) =>
    """
    Bind this input notifier to `cli`.
    """
    _cli = cli

  fun ref apply(data: Array[U8] iso) =>
    """
    Append incoming terminal bytes and forward complete newline-delimited lines.
    """
    _buf.append(consume data)
    while true do
      let snap: String val = _buf.clone()
      try
        let nl = snap.find("\n")?
        let line = snap.trim(0, USize.from[ISize](nl))
        let rest = snap.trim(USize.from[ISize](nl) + 1)
        _buf = recover iso String end
        _buf.append(rest)
        _cli.submit_line(line)
      else
        break
      end
    end

  fun ref dispose() =>
    """
    Clean up when terminal input is detached or closed.
    """
    None
