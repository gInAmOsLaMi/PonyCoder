use "signals"

class _CLISigIntNotify is SignalNotify
  """
  Forwards OS `SIGINT` (Ctrl+C) signals to `CoderCLI` so active turns cancel cleanly.
  """
  let _cli: CoderCLI

  new iso create(cli: CoderCLI) =>
    """
    Create a `SIGINT` signal notifier bound to `cli`.
    """
    _cli = cli

  fun ref apply(count: U32): Bool =>
    """
    Notify `CoderCLI` when `SIGINT` arrives and keep the signal handler active (`true`).
    """
    _cli.on_sigint()
    true
