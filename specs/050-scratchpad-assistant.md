# 050 · Scratchpad assistant: suggestions, code from a description, and error fixes from a model

Status: Implemented · Phase 4 · Depends on: 047, 049

## Goal

The Scratchpad can use a language model the user runs, usually on the same Mac: while typing it shows the code that likely comes next in grey (Tab takes it); ⌘K writes or rewrites code from a sentence; and after an error, **Explain and fix** says what went wrong and offers the corrected snippet. It is off until the user turns it on and picks a model; then code goes only to the server they chose, and by default only to one on this Mac.

## Non-goals

- Running or downloading models. Warren talks to a server the user already runs (any server with the OpenAI-compatible HTTP API). Managing models is that server's job.
- Chat about the project, agents, or tool calls. The model writes code for the snippet and explains its errors; it never runs anything. Running stays the user's Run, with 047's approvals.
- Hosted model services as a goal. An address on another machine works when the user allows it, but nothing is tuned or tested for any particular service.
- An MCP tool. Agents bring their own model; this only helps a person typing in the window.

## App surface

- **Settings:** a brain button in the Scratchpad toolbar opens the assistant panel:
  - **Use a model for suggestions and writing code** (off by default).
  - **Server** (default `http://127.0.0.1:8000/v1`) and **API key**. The key is saved in the Keychain; the field shows only whether one is saved.
  - **Load models**, then **Model** (used for ⌘K and explanations) and **For suggestions while typing** ("Same model", or a smaller one).
  - **Suggest code while typing** (on).
  - **Allow a server on another machine** (off): with it off, an address that is not this Mac is refused before anything is sent.
  - The panel shows what the server answered ("1 model available", "The model server needs an API key").
- **While typing:** when typing pauses (0.45 s) at the end of a line, the model's continuation shows in grey after the cursor, over the following lines when it has several. **Tab** takes it all, **⌥→** takes the next word, **Esc** or any other edit drops it. Typing the same characters it shows keeps the rest. The 049 suggestion list takes precedence: while it is open, no grey text is asked for.
- **⌘K** (or the **Write** button): a bar above the editor asks "Describe the code to write", or "How should the selected code change?" when code is selected. The answer is written into a preview as it arrives. **Insert** (or Return) puts it at the cursor on a line of its own, or **Replace** puts it over the selection. **Cancel** (Esc) drops it. ⌘Z takes an insert back.
- **Explain and fix:** under an error, a button asks the model. Its short explanation appears under the error with the corrected snippet. **Apply the fix** replaces the code, and ⌘Z takes it back.
- **CLI** (additional): `warren scratch models`, `warren scratch suggest --at <line>:<col> [file|-]`, and `warren scratch write "<instruction>" [file|-]` use the same settings. `--endpoint` and `--model` override them, and the key comes from `WARREN_ASSISTANT_KEY` or the Keychain.

## Prior art

Surveyed 2026-12-01.

| Option | Verdict |
|---|---|
| **The OpenAI-compatible HTTP API** (`/v1/models`, `/v1/chat/completions` with server-sent events, `/v1/completions`) | **Used** as the one protocol. Local servers for Apple silicon (MLX-based servers such as oMLX and `mlx_lm.server`, llama.cpp's server, Ollama, LM Studio) all speak it, so Warren needs no per-server code. `URLSession`'s `bytes(for:)` reads the stream; no SDK is needed for three endpoints. |
| OpenAI's and other vendors' Swift SDKs | Not used: they target hosted services, add a dependency, and cover far more than three calls. |
| **Fill-in-the-middle prompts** (Qwen2.5-Coder, StarCoder, CodeLlama, DeepSeek-Coder, Codestral) | **Used when the model's name says it supports them**: the code before and after the cursor goes in the model's own special tokens through `/v1/completions`. This is what code models are trained for and the fastest way to get suggestions while typing. |
| **Chat prompting** for suggestions | **Used for every other model.** Measured with Inkling 2 Mini (26B mixture of experts, 3.4B active, 4-bit) on oMLX: 0.6 to 0.8 s per suggestion, and 2.4 s to write a ten-line TypeScript snippet. That model's `/v1/completions` applies its chat template, so it cannot fill in the middle. Answers are cleaned up: code fences removed, a repeated start of the line or end of the line dropped, cut where a line repeats (small models loop), at most eight lines. |
| Ghost text: grammar-aware engines, or an extra text view laid over the editor | Not used: the editor draws the suggestion itself after its own text (`draw(_:)`), with no change to the text or the undo stack. |

## Behavior

**Sending.** Nothing is sent while the assistant is off. When it is on:
- **While typing:** after a pause at the end of a line, the last 4,000 characters before the cursor and 1,500 after it go to the server, and only for typed edits (40 characters or fewer), not pastes, formats or inserted code.
- **⌘K** sends the instruction with the selection, or the last 6,000 characters of the snippet.
- **Explain and fix** sends the snippet, the error and the last 20 lines of output.
- **Context sent with every request:** the language, the runtime ("PHP 8.5.11, Laravel app booted"), the site's name and, for a Laravel site whose suggestions were read (049), its model class names, so the model writes code that runs in the scratchpad (no `<?php` needed, the last expression is shown, the app is booted).

**Addresses.** Only `http` and `https`. Without **Allow a server on another machine**, the host must be this Mac (`localhost`, `*.localhost`, `127.x`, `::1`). The API key goes in an `Authorization: Bearer` header and is kept in the Keychain (`dev.warren.assistant`, one item per server host and port). It is never written to a file, and `WARREN_ASSISTANT_KEY` overrides it.

**Requests.**
- **Timeouts:** 5 s for the model list, 15 to 30 s for a suggestion, and 120 s for a streamed answer.
- **Cancelling:** a new keystroke cancels a pending suggestion, and a suggestion that arrives after the text or cursor moved is dropped.
- **Errors:** a failure while typing shows once in the status line, and typing goes on. Failures from ⌘K and Explain and fix show in their own boxes.

**Fill-in-the-middle formats** are chosen from the model name:
- names with `qwen` and `coder`, or `codegemma`;
- `starcoder`;
- `codellama`;
- `deepseek` and `coder`;
- `codestral`.

**Footprint.** Nothing runs or polls while idle. A suggestion is one HTTP request after a pause in typing. The model's memory belongs to the server.

## Acceptance criteria

Checked means verified. How is in each line.

- [x] 1. Addresses: this Mac only unless allowed; http(s) only; the key as a bearer header and never without one set (`ModelClientTests.onlyThisMacUnlessAllowed`).
- [x] 2. The client lists models, chats, and maps 401 to "needs an API key" and other errors to their message; stream lines are read (`ModelClientTests`, with a stub `URLProtocol`).
- [x] 3. Fill-in-the-middle formats by model name; inline answers cleaned (fences, repeated starts, the end of the line, looping lines, eight lines); code blocks and fences; prompts carry the site, runtime and Laravel models (`CodeAssistantTests`).
- [x] 4. Settings are kept without the key, older files read with defaults, one Keychain item per host and port (`CodeAssistantTests.settingsAreKeptWithoutTheKey`).
- [x] 5. A real server (oMLX with Inkling 2 Mini, 2026-12-01): the model list, a TypeScript suggestion that maps without repeating `users.`, a PHP snippet written from a sentence, and an explanation whose fix defines the missing variable (`AssistantIntegrationTests`, opt-in with `WARREN_ASSISTANT_MODEL`, 2.7 to 7.4 s).
- [x] 6. The window (the real app with the same server):
  - Grey suggestions appeared after `array_map(`, and Tab inserted them.
  - ⌘K's Write showed the bar. "sort the words by length, longest first" was written into the preview, and Insert put it on a new line.
  - This found and fixed a looping suggestion (the same line eight times) and a suggestion asked for after inserting written code.
  - **Not verified in the window:** ⌥→, Explain and fix (covered by 5), the settings panel's Load models, and saving a key (the test used `WARREN_ASSISTANT_KEY`).
- [x] 7. `scripts/check.sh` passes.

## Test plan

- **Unit:** `ModelClientTests`, `CodeAssistantTests`.
- **Integration** (`WARREN_ASSISTANT_MODEL=<id> WARREN_ASSISTANT_KEY=… swift test --filter AssistantIntegrationTests`): any OpenAI-compatible server, default `http://127.0.0.1:8000/v1`.
- **Manual:**
  - Turn the assistant on, save a key and load models.
  - Type at the end of a line, then use Tab, ⌥→ and Esc.
  - Use ⌘K with and without a selection.
  - Cause an error and press Explain and fix, then Apply the fix and ⌘Z.

## Rollout

New: `config/scratchpad/assistant.json` (off by default) and a Keychain item when a key is saved. Nothing migrates; an older Warren ignores the file.

## Open questions

None.
