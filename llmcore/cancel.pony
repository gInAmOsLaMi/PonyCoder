use "collections"

interface tag CancelableWorker
  """
  Internal worker actor capable of immediately aborting its active network connection.
  """
  be abort_request()
    """
    Close the underlying socket and mark the request as cancelled.
    """

actor CancelToken
  """
  Thread-safe cancellation handle passed to `LLMClient` requests so callers can abort in-flight work.
  """
  var _cancelled: Bool = false
  let _workers: Array[CancelableWorker] = Array[CancelableWorker]

  new create() =>
    """
    Create a new active (non-cancelled) token.
    """
    None

  be attach(worker: CancelableWorker) =>
    """
    Register a network worker with this token; aborts immediately if already cancelled.
    """
    if _cancelled then
      worker.abort_request()
    else
      _workers.push(worker)
    end

  be cancel() =>
    """
    Cancel all attached workers immediately. Idempotent.
    """
    if _cancelled then return end
    _cancelled = true
    for w in _workers.values() do
      w.abort_request()
    end
    _workers.clear()
