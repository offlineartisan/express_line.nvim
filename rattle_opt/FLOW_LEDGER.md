# Flow Ledger — `tjdevries/express_line.nvim`

## 1. Rules & Policy Audit (Step 1)
- **Effective license:** MIT (`LICENSE` at repo root; no copyleft headers in any file under `lua/el/`). `rattle-opt` may be pushed publicly to `offlineartisan/express_line.nvim`.
- **AI policy:** None stated in repo. Use standard rattlecage AI disclosure.
- **Issue-first rule:** None.
- **Base branch & template:** `master` (`30f04edb9647d9ea7c08d0bdbfad33faf5bcda57`), no `.github/pull_request_template.md`.
- **Required tests/checks:** No upstream test suite; tested with `nvim --headless` (`NVIM v0.12.6`, LuaJIT 2.1.1795877850) + `plenary.busted` and standalone `luajit`.
- **Open PRs:**
  - `#69` (`feat: modernize for Neovim 0.10+, drop plenary dependency`): API replacements only; architecture unchanged; does not fix `sections.lua:84` or optimize `processor.lua`.
  - `#64` (`Update vim.lsp.buf_get_clients to vim.lsp.get_clients`): touches `init.lua`, `meta.lua`, `plugins/lsp_status.lua`.
  - `#63` (`functions that return individual git change data`): touches `extensions.lua`, `README.md`.
- **Two separate PRs:**
  1. Bug fix PR (`fix/highlight-table-args`): fix swapped argument order in `lua/el/sections.lua:84` (`v(higroup, window, buffer)` -> `v(window, buffer, higroup)`).
  2. Optimization PR (`perf/processor-coalesce-fastpath`): pre-compile coalesced static/dynamic plan in `lua/el/processor.lua`, reuse output slot array, skip `os.time()` syscalls and `waiting`/`effects`/`final` table allocations on the common non-coroutine/non-effect path.

## 2. Proved Rattle Crates (Steps 2–3)
- **Host:** Linux x86-64, AMD Ryzen 9 7900X3D, Bazel 9.3.1, Rattle + AnTT.
- **Command:** `bazel test --disk_cache="$HOME/.cache/rattle-bazel-disk-cache" --local_resources=cpu=4 --nocache_test_results //... && bazel build --disk_cache="$HOME/.cache/rattle-bazel-disk-cache" --local_resources=cpu=4 //:el_bridge //:libel_rattle.so`
- **Crates:**
  - `//base:el_base` (`#![total]`, `proved = True`, **0 axioms**, **0 `unproved`**): models upstream `processor.lua` item evaluation (`render_items_base`) against `specs.eval-items`, including static slices, dynamic slices, invalid items (`""`), and `nil` truncation. `//base:el_base_test` PASSED.
  - `//opt:el_opt` (`#![total]`, `proved = True`, **0 axioms**, **0 `unproved`**): models `compile_plan_opt` + `render_plan_opt` + `compile_and_render_opt`. Proves `m <= n`, `plan_max_from <= total_max_from`, and universal byte-for-byte equivalence `eval_plan (compile_plan_opt ...) dp doffs dlens dbuf == eval_items ... dp doffs dlens dbuf` for ALL dynamic outputs `(dp, doffs, dlens, dbuf)`. `//opt:el_opt_test` PASSED.
  - `//:el_bridge` + `//:libel_rattle.so`: exports `el_rattle_render_items_base`, `el_rattle_compile_plan_opt`, `el_rattle_render_plan_opt`, `el_rattle_compile_and_render_opt`. `objdump -d` confirms **0 `ud2` traps** in all 4 exported functions.

## 3. Planted-Bug Checks (Steps 3–4)
- **Rattle `el_base`:** mutated `if dp[i] == 0` -> `if dp[i] == 99` in `base/src/lib.rt` -> `bazel test //base:el_base_test` REFUSED (CAUGHT). Restored.
- **Rattle `el_opt`:** dropped trailing static run flush in `opt/src/lib.rt` -> `bazel test //opt:el_opt_test` REFUSED (CAUGHT). Restored.
- **Native tests:** recorded on topic branches in Step 4.

## 4. Direct FFI Parity & Pinned CPU-0 Benchmarks (Steps 2–4)
- **Host:** Linux x86-64, AMD Ryzen 9 7900X3D, pinned CPU 0 (`flock /tmp/rattlecage-bench-cpu0.lock taskset -c 0`), 30 interleaved rounds after warm-up.
- **Parity:** 11/11 cases pass with 0 byte differences across `upstream-shipped`, `native-backport`, `rattle-base FFI`, and `rattle-opt FFI` (both standalone `luajit` and `nvim --headless`).

### Standalone LuaJIT 2.1.1795877850 (`test_and_bench.lua`, 20,000 iters/round x 30 rounds)

| Workload | Items -> Plan | `upstream-shipped` | `native-backport` | Speedup | `rattle-base` FFI | `rattle-opt` FFI |
|---|---:|---:|---:|---:|---:|---:|
| `default_statusline_23` | 23 -> 8 | 1526.1 ns | 140.7 ns | **10.85x** | 39.5 ns | 23.4 ns (1.69x) |
| `pure_static_12` | 12 -> 1 | 876.9 ns | 0.6 ns | **1447.94x** | 26.6 ns | 15.6 ns (1.71x) |
| `all_dynamic_5` | 5 -> 5 | 845.8 ns | 197.0 ns | **4.29x** | 19.6 ns | 20.9 ns (0.94x) |

### Real Neovim Headless (`NVIM v0.12.6`, `bench_nvim.lua`, 5,000 iters/round x 30 rounds)

| Workload | Items | `upstream-shipped` | `native-backport` | Speedup |
|---|---:|---:|---:|---:|
| `default_generator` (real `extensions.mode`, `builtin.file`, builtins) | 19 | 1731.1 ns | 485.2 ns | **3.57x** |
| `pure_static_builtins` (10 builtin statusline strings) | 10 | 873.2 ns | 22.8 ns | **38.32x** |
| `dynamic_with_effect` (5 dynamic items incl. `sections.maximum_width`) | 5 | 1398.9 ns | 876.5 ns | **1.60x** |

## 5. Backport Triage & Cost
- **Bucket A (backported to `lua/el/processor.lua`):** compile-time coalescing of adjacent static/invalid items, pure-static fast path, pre-allocated reusable output array for dynamic slots, lazy allocation of `waiting`/`effects`/`final`, skipping `os.time()` syscalls when `waiting_n == 0`.
- **Bucket B (Rattle-only):** machine-checked totality/bounds proofs and C ABI byte-buffer zero-copy kernels (`libel_rattle.so`).
- **Maintenance cost:** ~75 net lines in `lua/el/processor.lua`, zero new dependencies, zero public API changes.
