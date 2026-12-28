# Target Sheet — `tjdevries/express_line.nvim`

## 1. Repository & Upstream Policy

- **Upstream URL:** `https://github.com/tjdevries/express_line.nvim`
- **Fork URL:** `https://github.com/offlineartisan/express_line.nvim`
- **Upstream HEAD at audit:** `30f04edb9647d9ea7c08d0bdbfad33faf5bcda57` (`master`)
- **PR Base Branch:** `master`
- **Root License:** MIT (`LICENSE`)
- **Target File Licenses:** MIT (no per-file copyleft headers or SPDX conflicts in `lua/el/processor.lua`, `lua/el/sections.lua`, `lua/el/init.lua`, `lua/el/meta.lua`)
- **Copyleft Boundary:** Permissive only (MIT). Standard `rattlecage` workflow applies; `rattle-opt` branch may be pushed publicly to `origin`.
- **AI Policy:** None stated (`CONTRIBUTING.md` absent, `.github/` absent, `README.md` has no AI restrictions or issue-first rule). Standard rattlecage AI disclosure applies.
- **Formatting & Style:** `stylua.toml` specifies `column_width = 120`, `line_endings = "Unix"`, `indent_type = "Spaces"`, `indent_width = 2`, `quote_style = "AutoPreferDouble"`, `no_call_parentheses = true`. Note that `lua/el/processor.lua` and `lua/el/sections.lua` predate `stylua.toml` and use mixed quotes locally; match surrounding file style cleanly without unrelated reformatting.
- **Work in Flight (Open PRs on `tjdevries/express_line.nvim`):**
  - **PR #69** (`feat: modernize for Neovim 0.10+, drop plenary dependency`): replaces deprecated Neovim APIs (`table.getn` -> `#waiting`, `vim.tbl_flatten`, `plenary.job` -> `vim.system`, quote formatting) across 13 files; explicitly states "Architecture unchanged — same luaeval pattern, same metatable-based buffer/window objects, same subscription model". Does **not** coalesce static items, does **not** eliminate per-redraw `os.time()` syscalls / table allocations in `processor.lua`, and does **not** fix the swapped argument order in `sections.lua:84`.
  - **PR #64** (`Update vim.lsp.buf_get_clients to vim.lsp.get_clients`): touches `init.lua`, `meta.lua`, `plugins/lsp_status.lua`. No overlap with our targets (`sections.lua` and `processor.lua`).
  - **PR #63** (`functions that return individual git change data`): touches `extensions.lua`, `README.md`. No overlap with our targets (`sections.lua` and `processor.lua`).

## 2. Intended Execution Environments & Build Matrix

| Target / Preset | Hot-Path Backend | Runtime / Arch | Default FP Contraction | Stack Constraints | Verification Method |
|---|---|---|---|---|---|
| Neovim on Linux x86-64 (default) | LuaJIT 2.1 (`NVIM v0.12.6`) | x86-64 AMD Ryzen 9 7900X3D | N/A (exact integer/byte/string ops) | Lua stack (shallow, O(1) depth) | Native (`nvim --headless` + `plenary.busted`, `luajit`) |
| Standalone LuaJIT x86-64 | LuaJIT 2.1.1795877850 | x86-64 Linux | N/A | Lua stack | Native (`luajit` + `ffi.load` parity & bench) |
| Rattle x86-64 FFI reference | `libel_rattle.so` (`-O3`, whole-program) | x86-64 Linux, Bazel + Rattle | N/A (exact `u8`/`usize` byte ops) | Bounded non-recursive loops | Native (`bazel test` + LuaJIT `ffi.load`) |
| Neovim on macOS / ARM64 / Windows | LuaJIT 2.1 | ARM64 / x86-64 | N/A | Lua stack | Not tested (remote Mac unreachable) |

## 3. Configuration Options

| Option | Default | Effect on Output | Effect on Speed or Memory | Upstream Tests |
|---|---|---|---|---|
| `el.setup({ generator = ... })` | `default_statusline_generator` | Defines statusline items list (strings, functions, coroutines, effects) | Static-to-dynamic item ratio determines plan compaction | No existing test suite upstream; we add plenary busted specs |
| `sections.highlight(higroup, contents)` | `higroup` string or `{ active, inactive }`, `contents` string / function / table | Wraps content in `%#<higroup>#<content>%*` | Table path currently broken on upstream (`v(higroup, window, buffer)`) | Regression test added (RED on upstream) |

## 4. Shipped-Build Impact Truth Table

- `lua/el/sections.lua` (`sections.highlight` table branch): executed whenever a user passes a table of items to `sections.highlight("GroupName", { ... })`. Fixes swapped `(window, buffer, higroup)` arguments.
- `lua/el/processor.lua` (`processor.new`): executed on **every Neovim statusline redraw** via `el.run(win_id)` -> `el._window_status_lines[win_id][bufnr]()`. Every user of `express_line.nvim` runs this path continuously on cursor movement, typing, scrolling, and window redraws.

## 5. Exactness & Behavioral Contract

- **Regime A (Exact Byte / String Equivalence):** 0 byte difference.
- **Two references:**
  1. **Previous implementation (compatibility oracle):** unmodified `lua/el/processor.lua` (`30f04ed`) evaluated on deterministic statusline workloads (default generator shape, pure-static, all-dynamic, mixed runs, `nil`-truncating items, error-throwing items, invalid non-string/non-function items, coroutine-returning items, `maximum_width` effect items, invalid `win_id`).
  2. **Independent specification reference:** `el_base` / `el_opt` proved Rattle kernels (`rattle_opt/base/`, `rattle_opt/opt/`) implementing the mathematical `eval_items` specification in AnTT (`0` axioms).
- Exact edge-case invariants preserved:
  - `not vim.api.nvim_win_is_valid(win_id)` returns `nil`.
  - Fresh `meta.Buffer:new(bufnr)` per redraw whenever dynamic items are evaluated.
  - All dynamic functions execute in original order `1..#items` via `pcall(fn, window, buffer)`.
  - Failed `pcall` resolves to `""`; invalid non-string/non-function item resolves to `""`.
  - Returning `nil` from a dynamic item truncates output at that slot (matching `ipairs(statusline)` stopping at the first `nil`), while still invoking later dynamic functions and coroutines in the pass.
  - Coroutines are polled with the same 2-second `os.time()` deadline only when at least one dynamic item returns a `'thread'`.
  - Effects (`second return value` from non-thread dynamic items) are applied in order during final assembly before the first `nil`.

## 6. Stack & Allocation Budget

- Upstream allocates 4 fresh tables (`waiting`, `statusline`, `effects`, `final`) + `meta.Buffer` per redraw and executes 2 `os.time()` syscalls (aborted LuaJIT traces) on every redraw even with 0 coroutines.
- Native backport pre-compiles the item plan once in `processor.new`, reuses the static-filled output slot array, skips `waiting`/`effects`/`final` table allocations in the common non-coroutine/non-effect path, skips `os.time()` when no coroutines exist, and avoids `meta.Buffer:new` on pure-static plans.

## 7. Role of Rattle on Each Target

- **x86-64 Linux:** Proved Rattle kernels (`el_base`, `el_opt`, `el_bridge`, `libel_rattle.so`) formally verify exact byte-for-byte equivalence of segment coalescing + compiled plan evaluation (`0` axioms) and serve as direct LuaJIT `ffi.load` parity oracle and native ceiling reference.
- **Shipped upstream PRs:** Pure idiomatic Lua in `lua/el/sections.lua` (bug fix PR) and `lua/el/processor.lua` (optimization PR), zero Rattle files or dependencies.
