#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RATTLE_OPT="$ROOT/rattle_opt"
DISK_CACHE="${RATTLE_BAZEL_DISK_CACHE:-$HOME/.cache/rattle-bazel-disk-cache}"

echo "[1/5] Bazel proof & unit tests (0 axioms, --nocache_test_results)"
(
  cd "$RATTLE_OPT"
  bazel test --disk_cache="$DISK_CACHE" --local_resources=cpu=4 --nocache_test_results //...
  bazel build --disk_cache="$DISK_CACHE" --local_resources=cpu=4 //:el_bridge //:libel_rattle.so
  mkdir -p build
  cp -f bazel-bin/libel_rattle.so build/
)

echo "[2/5] Verify 0 axioms / 0 unproved in Rattle proofs"
if grep -rnI -E 'axiom|unproved|proved = False' "$RATTLE_OPT/base" "$RATTLE_OPT/opt" "$RATTLE_OPT/src" "$RATTLE_OPT/proofs"; then
  echo "FAIL: found axiom/unproved"
  exit 1
fi
echo "OK: 0 axioms, 0 unproved"

echo "[3/5] Verify 0 ud2 traps in exported el_rattle_* functions"
if objdump -d "$RATTLE_OPT/build/libel_rattle.so" | awk '/<el_rattle_/,/^$/' | grep -q '\bud2\b'; then
  echo "FAIL: ud2 found in exported kernel"
  exit 1
fi
echo "OK: 0 ud2 in exported el_rattle_* functions"

echo "[4/5] LuaJIT direct FFI parity & pinned CPU-0 benchmark"
(
  cd "$ROOT"
  flock /tmp/rattlecage-bench-cpu0.lock taskset -c 0 luajit "$RATTLE_OPT/lua_harness/test_and_bench.lua" "$RATTLE_OPT/build/libel_rattle.so" all
)

echo "[5/5] Neovim headless parity & pinned CPU-0 benchmark"
(
  cd "$ROOT"
  nvim --headless -u NONE --cmd "set rtp+=.,/home/offlineartisan/.local/share/nvim/lazy/plenary.nvim" \
    -c "lua arg = {'$RATTLE_OPT/build/libel_rattle.so', 'parity'}; dofile('$RATTLE_OPT/lua_harness/test_and_bench.lua')" \
    -c "qa!"
  flock /tmp/rattlecage-bench-cpu0.lock taskset -c 0 nvim --headless -u NONE \
    --cmd "set rtp+=.,/home/offlineartisan/.local/share/nvim/lazy/plenary.nvim" \
    -c "luafile $RATTLE_OPT/lua_harness/bench_nvim.lua" -c "qa!"
)

echo "ALL CHECKS PASSED"
