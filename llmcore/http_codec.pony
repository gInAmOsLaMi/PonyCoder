use "collections"

primitive _URLParser
  fun parse(url: String): (Bool, String, String, String) ? =>
    """
    Parse `http(s)://host[:port]/path` into `(is_tls, host, port, path)`.
    """
    (let is_tls, let default_port, let rest) =
      if url.compare_sub("https://", 8) == Equal then
        (true, "443", url.trim(8))
      elseif url.compare_sub("http://", 7) == Equal then
        (false, "80", url.trim(7))
      else
        error
      end

    let slash_idx =
      try
        rest.find("/")?
      else
        ISize.from[USize](rest.size())
      end

    let host_port = rest.trim(0, USize.from[ISize](slash_idx))
    let path =
      if USize.from[ISize](slash_idx) < rest.size() then
        rest.trim(USize.from[ISize](slash_idx))
      else
        "/"
      end

    if host_port.size() == 0 then error end

    try
      let colon_idx = host_port.find(":")?
      let host = host_port.trim(0, USize.from[ISize](colon_idx))
      let port = host_port.trim(USize.from[ISize](colon_idx) + 1)
      (is_tls, host, port, path)
    else
      (is_tls, host_port, default_port, path)
    end

primitive _HTTPFormatter
  fun build_post(
    host: String,
    path: String,
    headers: Map[String, String] val,
    body: String)
    : String
  =>
    let out = recover iso String(body.size() + 512) end
    out.append("POST " + path + " HTTP/1.1\r\n")
    out.append("Host: " + host + "\r\n")
    out.append("Connection: close\r\n")
    out.append("Content-Length: " + body.size().string() + "\r\n")
    for (k, v) in headers.pairs() do
      out.append(k + ": " + v + "\r\n")
    end
    out.append("\r\n")
    out.append(body)
    consume out
