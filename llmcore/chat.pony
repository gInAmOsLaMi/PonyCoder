use "collections"

primitive RoleSystem
  """
  System instruction role.
  """
  fun string(): String => "system"

primitive RoleUser
  """
  User prompt role.
  """
  fun string(): String => "user"

primitive RoleAssistant
  """
  Assistant response role.
  """
  fun string(): String => "assistant"

type ChatRole is (RoleSystem | RoleUser | RoleAssistant)

class val ChatMessage
  """
  An immutable single message in a multi-turn conversation.
  """
  let role: ChatRole
  let content: String

  new val create(role': ChatRole, content': String) =>
    """
    Create a chat message with a role and text content.
    """
    role = role'
    content = content'

class ChatHistory
  """
  Mutable conversation history builder that produces an immutable snapshot for thread-safe requests.
  """
  let _messages: Array[ChatMessage] = Array[ChatMessage]

  new create(system_prompt: (String | None) = None) =>
    """
    Initialize an empty chat history, optionally seeded with a system instruction.
    """
    match system_prompt
    | let sys: String if sys.size() > 0 =>
      _messages.push(ChatMessage(RoleSystem, sys))
    end

  fun ref system(content: String): ChatHistory =>
    """
    Append a system instruction message.
    """
    _messages.push(ChatMessage(RoleSystem, content))
    this

  fun ref user(content: String): ChatHistory =>
    """
    Append a user message.
    """
    _messages.push(ChatMessage(RoleUser, content))
    this

  fun ref assistant(content: String): ChatHistory =>
    """
    Append an assistant message.
    """
    _messages.push(ChatMessage(RoleAssistant, content))
    this

  fun ref append(msg: ChatMessage): ChatHistory =>
    """
    Append an existing `ChatMessage`.
    """
    _messages.push(msg)
    this

  fun ref clear() =>
    """
    Remove all messages from the history.
    """
    _messages.clear()

  fun size(): USize =>
    """
    Return the number of messages currently stored.
    """
    _messages.size()

  fun snapshot(): Array[ChatMessage] val =>
    """
    Return an immutable `val` copy of the message list suitable for sending across actors.
    """
    let len = _messages.size()
    let out: Array[ChatMessage] iso = recover iso Array[ChatMessage](len) end
    for msg in _messages.values() do
      out.push(msg)
    end
    consume out
