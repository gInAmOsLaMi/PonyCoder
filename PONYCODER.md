# PonyCoder Workspace Instructions

## Build & Test Commands
- **Build main binary:** `ponyc -Dopenssl_3 -p . . -o build`
- **Run `llmcore` tests:** `ponyc -Dopenssl_3 llmcore -o build && ./build/llmcore`
- **Run `llmtools` tests:** `ponyc llmtools -o build && ./build/llmtools`
- **Run `llmagent` tests:** `ponyc -Dopenssl_3 -p . llmagent -o build && ./build/llmagent`
- **Run `llmcli` tests:** `ponyc -Dopenssl_3 -p . llmcli -o build && ./build/llmcli`

## Package Architecture
- `llmcore`: Zero-dependency HTTP/HTTPS + SSE/NDJSON streaming client, drivers (`OpenAIDriver`, `AnthropicDriver`, `GeminiDriver`, `OllamaDriver`), `CancelToken`, retry backoff, and `ResponseMetadataParser`.
- `llmtools`: Provider tool schemas/codecs (`OpenAIToolCodec`, `AnthropicToolCodec`, `GeminiToolCodec`), `ToolConversation`, `ToolRegistry`, and built-in workspace tools (`read_file`, `write_file`, `edit_file`, `list_dir`, `search_files`, `run_command`).
- `llmagent`: `CoderAgent` streaming tool loop, `AgentScratchpad` (`update_plan`), sliding-window context compaction, and `requires_approval` safety gates.
- `llmcli`: Interactive REPL + one-shot `-p` CLI, persistent `.ponycoder.json` config (`CLIConfigStore`), `ProjectContextLoader`, and `/exit` subshell runner.

## Coding Conventions
- Keep all packages zero-dependency using only Pony standard library modules (`collections`, `files`, `json`, `net`, `process`, `time`, `pony_test`).
- Include docstrings (`"""..."""`) on all public primitives, classes, actors, constructors, functions, and behaviors.
- Always run `ponyc` and the affected package test binary via `run_command` after editing `.pony` files to verify changes compile and pass tests.
