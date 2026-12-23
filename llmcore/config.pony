use "collections"

// Immutable snapshot passed safely across actors when executing a call
class val RuntimeProfile
  """
  An immutable snapshot of validated LLM configuration settings.
  """
  let base_url: String
  let api_key: String
  let model: String
  let driver: LLMDriver val

  new val create(
    base_url': String,
    api_key': String,
    model': String,
    driver': LLMDriver val)
  =>
    base_url = base_url'
    api_key = api_key'
    model = model'
    driver = driver'

// Dynamic, always-configurable package entry point
class LLMConfig
  """
  Mutable builder used to configure and resolve an LLM runtime profile.
  """
  var _base_url: String
  var _api_key: String
  var _model: String
  var _driver: (LLMDriver val | None)

  new create() =>
    _base_url = ""
    _api_key = ""
    _model = ""
    _driver = None

  // Dynamic setters to reconfigure at any point in the lifecycle
  fun ref base_url(url: String): LLMConfig ref =>
    _base_url = url
    this

  fun ref api_key(key: String): LLMConfig ref =>
    _api_key = key
    this

  fun ref model(m: String): LLMConfig ref =>
    _model = m
    this

  fun ref driver(d: LLMDriver val): LLMConfig ref =>
    _driver = d
    this

  // Validates and produces a thread-safe snapshot for the caller's HTTP layer
  fun resolve(): RuntimeProfile val ? =>
    match _driver
    | let d: LLMDriver val =>
      if (_base_url.size() == 0) or (_model.size() == 0) then
        error
      end
      RuntimeProfile(_base_url, _api_key, _model, d)
    else
      error
    end
