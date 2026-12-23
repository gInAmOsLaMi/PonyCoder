# PonyCoder

A fast, zero-dependency AI coding assistant written in pure [Pony](https://ponylang.io).

PonyCoder connects directly to **OpenAI**, **Anthropic**, **Google Gemini**, and local **Ollama** models over native Pony `net` TCP/TLS sockets—streaming responses in real time, executing workspace file and shell tools safely with approval gates, and running either as an interactive terminal REPL or a headless CI tool.

## Status

PonyCoder is beta quality software that will change frequently. Expect breaking changes. That said, you should feel comfortable using it in your projects.

## Features

- **Multi-Provider Support (`llmcore`):** Native drivers for OpenAI (`gpt-5.4`), Anthropic (`claude-sonnet-4-6`), Google Gemini (`gemini-2.5-pro`), and Ollama (`qwen3`), plus any OpenAI-compatible endpoint.
- **Resilient Transport:**
  - Real-time SSE/NDJSON token streaming.
  - `CancelToken` socket abort handles for immediate mid-stream cancellation.
  - Automatic exponential backoff retries on transient HTTP `429`, `502`, `503`, and `504` errors.
  - Normalized `ResponseMetadata` tracking prompt/completion token usage and `finish_reason` truncation detection.
- **Codebase & Shell Intelligence (`llmtools`):**
  - Read-only tools (run automatically): `read_file` (with optional `start_line`/`end_line` slicing), `list_dir`, and zero-dependency `search_files` (substring, case-insensitive, and `*` wildcard search).
  - Mutating tools (`requires_approval = true`): `write_file`, `edit_file`, and `run_command` (with configurable process timeout and 16 KB stdout/stderr output truncation).
  - Workspace path traversal protection (`..` blocked).
- **Autonomous Coding Agent (`llmagent`):**
  - Multi-turn streaming tool loop with parallel tool execution.
  - `AgentScratchpad` (`update_plan`) structured subtask checklist and persistent working notes across multi-step refactors.
  - Automatic sliding-window context compaction that preserves assistant/tool-result turn pairs.
  - Interactive `[y/N]` tool approval gates and clean mid-turn cancellation (`agent.cancel()`).
- **Terminal Ergonomics & Automation (`llmcli`):**
  - Interactive REPL with `Ctrl+C` (`SIGINT`) turn interruption and `/exit` subshell suspension (`back`, `pc`, or `Ctrl+D` returns to PonyCoder).
  - Headless one-shot mode (`-p "fix tests"`) with POSIX exit codes (`0` on success, `1` on error, `130` on interrupt).
  - Persistent `.ponycoder.json` / `~/.ponycoder.json` configuration and automatic `PONYCODER.md` project context injection.

## Prerequisites

- **Pony compiler (`ponyc`):** `0.58+` (tested on `0.78.2`)
- **OpenSSL 3 :** Required for HTTPS provider endpoints (`-Dopenssl_3.0.x`)
- **OpenSSL 4 :** Required for HTTPS provider endpoints (`-Dopenssl_4.0.x`)
- **GNU Make** *(optional)*: For one-command builds, tests, and installation

## Quick Start

### 1. Build & Run All Tests

```bash
# Build the PonyCoder binary into ./build/PonyCoder
make build

# Run all 4 package test suites (llmcore, llmtools, llmagent, llmcli)
make test
```

You can also run individual test suites or compile directly without `make`:

```bash
# Individual Make targets
make test-core
make test-tools
make test-agent
make test-cli

# Direct ponyc commands
ponyc -Dopenssl_3.0.x llmcore -o build && ./build/llmcore
ponyc llmtools -o. build && ./build/llmtools
ponyc -Dopenssl_3.0.x -p . llmagent -o build && ./build/llmagent
ponyc -Dopenssl_3.0.x -p . llmcli -o build && ./build/llmcli
ponyc -Dopenssl_3.0.x -p . . -o build

ponyc -Dopenssl_4.0.x llmcore -o build && ./build/llmcore
ponyc llmtools -o. build && ./build/llmtools
ponyc -Dopenssl_4.0.x -p . llmagent -o build && ./build/llmagent
ponyc -Dopenssl_4.0.x -p . llmcli -o build && ./build/llmcli
ponyc -Dopenssl_4.0.x -p . . -o build
```

### 2. Optional Global Install

```bash
sudo make install
# Installs binary as `ponycoder` in /usr/local/bin
```

## Usage

### Interactive REPL Mode

```bash
./build/PonyCoder
```

By default, PonyCoder connects to local Ollama (`http://localhost:11434`, model `qwen3`). You can switch providers and persist settings right inside the session:

```text
> /provider openai
> /key sk-...
> /model gpt-5.4
> /save global
```

### Headless One-Shot Mode (CI & Scripts)

```bash
# Read-only analysis (exits 0 on completion, 1 on error)
./build/PonyCoder -p "Summarize the actor architecture in llmagent/"

# Allow mutating tools (write_file, edit_file, run_command) non-interactively with -y
./build/PonyCoder -p "Fix failing unit tests and verify with ponyc" -y

# Target a specific workspace directory
./build/PonyCoder -C /path/to/repo -p "Explain main.pony"
```

## CLI Flags

| Flag | Description |
| :--- | :--- |
| `-p <prompt>`, `--prompt <prompt>` | Run a single prompt headlessly and exit (`0` on success, `1` on error) |
| `--prompt=<prompt>` | Alternative equals-delimited syntax for one-shot prompts |
| `-y`, `--yes` | Auto-approve mutating tools (`write_file`, `edit_file`, `run_command`) |
| `-C <dir>`, `--dir <dir>` | Set the workspace root directory (default: `.`) |

## Slash Commands

| Command | Description |
| :--- | :--- |
| `/help` | Show available commands |
| `/status` | Display active provider, model, base URL, API key status, and auto-approve mode |
| `/provider <name>` | Switch provider (`openai`, `anthropic`, `gemini`, or `ollama`) |
| `/model <name>` | Switch active model (e.g. `/model gpt-5.4-mini`) |
| `/key <api_key>` | Set or update the provider API key |
| `/url <base_url>` | Override the provider endpoint base URL |
| `/save [global]` | Save current configuration to `./.ponycoder.json` (or `~/.ponycoder.json` with `global`) |
| `/reload` | Reload `<workspace>/PONYCODER.md` project instructions into the system prompt |
| `/auto` | Toggle automatic approval for mutating tools (`write_file`, `edit_file`, `run_command`) |
| `/cancel` | Cancel an active LLM stream or tool loop (same as pressing `Ctrl+C`) |
| `/clear` | Clear conversation history and reset the task scratchpad |
| `/exit` | Suspend PonyCoder into an interactive shell (`back`, `pc`, or `Ctrl+D` returns) |
| `/quit` | Exit PonyCoder completely |

## Built-in Agent Tools

| Tool Name | Approval Required | Description |
| :--- | :---: | :--- |
| `read_file` | No | Read file contents relative to workspace root (`path`, optional `start_line`, `end_line`) |
| `list_dir` | No | List directory contents relative to workspace root (`path`) |
| `search_files` | No | Recursively search workspace files by substring or `*` wildcard (`query`, `path`, `case_sensitive`, `max_results`) |
| `update_plan` | No | Maintain a structured subtask checklist (`pending`, `in_progress`, `completed`, `blocked`) and working notes |
| `write_file` | **Yes** | Create or overwrite a workspace file (`path`, `content`) |
| `edit_file` | **Yes** | Replace an exact target block inside an existing file (`path`, `old_text`, `new_text`) |
| `run_command` | **Yes** | Execute a shell command in the workspace with watchdog timeout (`timeout_ms`, default 30s) and 16 KB output cap |

## Configuration & Project Context

### Configuration Precedence
PonyCoder merges settings in the following order (highest priority first):
1. **CLI Flags:** `-y` / `--yes`, `-C` / `--dir`, `-p` / `--prompt`
2. **Environment Variables:** `PONYCODER_PROVIDER`, `PONYCODER_MODEL`, `PONYCODER_BASE_URL`, `PONYCODER_API_KEY`
3. **Workspace Config:** `./.ponycoder.json`
4. **Global Config:** `~/.ponycoder.json`
5. **Built-in Defaults:** `ollama` (`http://localhost:11434`, `qwen3`)

Example `.ponycoder.json`:

```json
{
  "provider": "openai",
  "model": "gpt-5.4",
  "base_url": "https://openai.com",
  "api_key": "sk-...",
  "auto_approve": false
}
```

### Project Instructions (`PONYCODER.md`)
If a `PONYCODER.md` (or `AGENTS.md`) file exists in your workspace root, PonyCoder automatically reads up to 16 KB on startup (and on `/reload`) and appends it to `CoderAgent`'s system prompt.

## Package Architecture

```text
PonyCoder/
├── main.pony        # Entrypoint delegating to CoderCLI
├── Makefile         # Build, test, and install targets
├── PONYCODER.md     # Workspace instructions auto-injected into system prompt
├── llmcore/         # HTTP/HTTPS & SSE/NDJSON transport, provider drivers, retries, CancelToken, metadata
├── llmtools/        # Tool schemas, multi-provider codecs, ToolRegistry, built-in FS/search/shell tools
├── llmagent/        # CoderAgent loop, AgentScratchpad (update_plan), context window compaction
├── llmcli/          # CoderCLI REPL, arg/command parsers, config store, context loader, signal & subshell handlers
└── llmtui/          # CoderTUI REPL, Terminal User Interface

```

## Coding Conventions

- **Zero External Dependencies:** Uses only Pony standard library modules (`collections`, `constrained_types`, `files`, `json`, `net`, `process`, `signals`, `time`, `pony_test`).
- **Actor Isolation & Capabilities:** Network I/O, child processes, scratchpad state, and CLI sessions are isolated inside dedicated actors with explicit `iso`/`val`/`tag` capabilities.
- **Documentation & Verification:** Every public primitive, class, actor, constructor, function, and behavior includes docstrings (`"""..."""`), and all 4 packages include comprehensive `pony_test` unit and mock-TCP integration suites.

## License

Licensed under the [2-Clause BSD License](LICENSE).

# PonyCoder
