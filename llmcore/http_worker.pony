use "collections"
use "net"
use "time"

primitive _RetryPolicy
  """
  Determines whether an HTTP status code is transient and computes backoff delays.
  """
  fun is_transient(status: U16): Bool =>
    (status == 429) or (status == 502) or (status == 503) or (status == 504)

  fun backoff_ns(attempt: USize): U64 =>
    // 500ms on attempt 1, 1000ms on attempt 2, 2000ms on attempt 3...
    let shift = if attempt > 0 then attempt - 1 else 0 end
    500_000_000 * (U64(1) << U64.from[USize](shift))

primitive _RawPassThroughDriver is LLMDriver
  fun endpoint(base_url: String, model: String): String => base_url
  fun headers(api_key: String): Map[String, String] val => recover val Map[String, String] end
  fun payload(model: String, input: String): String => input
  fun extract_output(raw_response: String): String => raw_response

actor _RawToResponseBridge is LLMResponseHandler
  let _target: LLMRawResponseHandler
  new create(target: LLMRawResponseHandler) => _target = target
  be on_llm_response(output: String) => _target.on_llm_raw_response(output)
  be on_llm_error(err: String) => _target.on_llm_error(err)

actor _LLMHTTPWorker is (TCPConnectionActor & ClientLifecycleEventReceiver[RuntimeBackend, RuntimeAsio] & CancelableWorker)
  var _tcp: TCPConnection = TCPConnection.none()
  let _auth: TCPConnectAuth
  let _sslctx: (SSLContext val | None)
  let _host: String
  let _port: String
  let _request: String
  let _driver: LLMDriver
  let _handler: LLMResponseHandler
  let _cancel: (CancelToken | None)
  let _timers: Timers
  let _max_retries: USize
  var _attempt: USize = 0
  var _buf: String iso = recover iso String end
  var _delivered: Bool = false
  var _aborted: Bool = false

  new plain(
    auth: TCPConnectAuth,
    host: String,
    port: String,
    request: String,
    driver: LLMDriver,
    handler: LLMResponseHandler,
    cancel: (CancelToken | None) = None,
    timers: Timers = Timers,
    max_retries: USize = 2)
  =>
    _auth = auth
    _sslctx = None
    _host = host
    _port = port
    _request = request
    _driver = driver
    _handler = handler
    _cancel = cancel
    _timers = timers
    _max_retries = max_retries
    match _cancel
    | let c: CancelToken => c.attach(this)
    end
    _connect()

  new ssl(
    auth: TCPConnectAuth,
    sslctx: SSLContext val,
    host: String,
    port: String,
    request: String,
    driver: LLMDriver,
    handler: LLMResponseHandler,
    cancel: (CancelToken | None) = None,
    timers: Timers = Timers,
    max_retries: USize = 2)
  =>
    _auth = auth
    _sslctx = sslctx
    _host = host
    _port = port
    _request = request
    _driver = driver
    _handler = handler
    _cancel = cancel
    _timers = timers
    _max_retries = max_retries
    match _cancel
    | let c: CancelToken => c.attach(this)
    end
    _connect()

  fun ref _connect() =>
    if _aborted or _delivered then return end
    _buf = recover iso String end
    match _sslctx
    | let ctx: SSLContext val =>
      _tcp = TCPConnection.ssl_client(_auth, ctx, _host, _port, "", this, this)
    else
      _tcp = TCPConnection.client(_auth, _host, _port, "", this, this)
    end

  be abort_request() =>
    if _delivered or _aborted then return end
    _aborted = true
    _delivered = true
    _tcp.close()
    _handler.on_llm_error("Request cancelled")

  be _retry_now() =>
    if _aborted or _delivered then return end
    _connect()

  fun ref _connection(): TCPConnection =>
    _tcp

  fun ref _on_connected() =>
    if _aborted then
      _tcp.close()
      return
    end
    _tcp.send(_request)

fun ref _on_received(data: Array[U8] iso): ReadAction =>
  if _aborted then return KeepReading end
  _buf.append(consume data)
  KeepReading

  fun ref _on_closed() =>
    if _delivered or _aborted then return end
    let raw_http: String val = _buf = recover iso String end
    _process_response(raw_http)

  fun ref _on_connection_failure(reason: ConnectionFailureReason) =>
    if _delivered or _aborted then return end
    _delivered = true
    let detail: String =
      match reason
      | ConnectionFailedDNS => "DNS lookup failed for " + _host
      | ConnectionFailedTCP => "TCP connection failed to " + _host
      | ConnectionFailedSSL => "TLS handshake failed with " + _host
      else
        "Connection failed to " + _host
      end
    _handler.on_llm_error(detail)

  fun ref _process_response(raw_http: String) =>
    let split_idx =
      try
        raw_http.find("\r\n\r\n")?
      else
        _delivered = true
        _handler.on_llm_error("Malformed HTTP response (no header separator)")
        return
      end

    let header_block = raw_http.trim(0, USize.from[ISize](split_idx))
    let raw_body = raw_http.trim(USize.from[ISize](split_idx) + 4)

    let status = _parse_status(header_block)
    let is_chunked = header_block.lower().contains("transfer-encoding: chunked")
    let body =
      if is_chunked then
        _decode_chunked(raw_body)
      else
        raw_body
      end

    if (status >= 200) and (status < 300) then
      _delivered = true
      let extracted = _driver.extract_output(body)
      if extracted.size() > 0 then
        _handler.on_llm_response(extracted)
      else
        _handler.on_llm_error("Driver failed to extract output: " + body)
      end
    elseif _RetryPolicy.is_transient(status) and (_attempt < _max_retries) then
      _attempt = _attempt + 1
      let delay = _RetryPolicy.backoff_ns(_attempt)
      let timer = Timer(_HTTPWorkerRetryNotify(this), delay, 0)
      _timers(consume timer)
    else
      _delivered = true
      _handler.on_llm_error("HTTP " + status.string() + ": " + body)
    end

  fun _parse_status(header_block: String): U16 =>
    try
      let sp1 = header_block.find(" ")?
      let rest = header_block.trim(USize.from[ISize](sp1) + 1)
      let sp2 = rest.find(" ")?
      rest.trim(0, USize.from[ISize](sp2)).u16()?
    else
      0
    end

  fun _decode_chunked(data: String): String =>
    let out = recover iso String end
    var pos: USize = 0
    while pos < data.size() do
      let line_end =
        try
          data.find("\r\n", ISize.from[USize](pos))?
        else
          break
        end
      let size_hex = data.trim(pos, USize.from[ISize](line_end))
      let chunk_size =
        try
          size_hex.usize(16)?
        else
          break
        end
      if chunk_size == 0 then break end
      let chunk_start = USize.from[ISize](line_end) + 2
      out.append(data.trim(chunk_start, chunk_start + chunk_size))
      pos = chunk_start + chunk_size + 2
    end
    consume out

class _HTTPWorkerRetryNotify is TimerNotify
  let _worker: _LLMHTTPWorker

  new iso create(worker: _LLMHTTPWorker) =>
    _worker = worker

  fun ref apply(timer: Timer, count: U64): Bool =>
    _worker._retry_now()
    false
