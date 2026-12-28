-- LuaJIT FFI parity + pinned benchmark harness for express_line.nvim
-- Compares:
--   1. upstream-shipped (unmodified lua/el/processor.lua)
--   2. native-backport  (coalesced plan + zero-allocation fast path in pure Lua)
--   3. rattle-base FFI  (libel_rattle.so: el_rattle_render_items_base)
--   4. rattle-opt FFI   (libel_rattle.so: el_rattle_compile_plan_opt + el_rattle_render_plan_opt)

local ffi = require("ffi")

ffi.cdef[[
typedef struct { long tv_sec; long tv_nsec; } timespec_t;
int clock_gettime(int clk_id, timespec_t *tp);

size_t el_rattle_render_items_base(
    size_t n,
    const uint8_t *kinds_ptr, size_t kinds_len,
    const size_t *soffs_ptr, size_t soffs_len,
    const size_t *slens_ptr, size_t slens_len,
    const uint8_t *sbuf_ptr, size_t sbuf_len,
    const uint8_t *dp_ptr, size_t dp_len,
    const size_t *doffs_ptr, size_t doffs_len,
    const size_t *dlens_ptr, size_t dlens_len,
    const uint8_t *dbuf_ptr, size_t dbuf_len,
    uint8_t *out_ptr, size_t out_len
);

size_t el_rattle_compile_plan_opt(
    size_t n,
    const uint8_t *kinds_ptr, size_t kinds_len,
    const size_t *soffs_ptr, size_t soffs_len,
    const size_t *slens_ptr, size_t slens_len,
    const uint8_t *sbuf_ptr, size_t sbuf_len,
    uint8_t *pkinds_ptr, size_t pkinds_len,
    size_t *poffs_ptr, size_t poffs_len,
    size_t *plens_ptr, size_t plens_len,
    size_t *pdyn_ptr, size_t pdyn_len,
    uint8_t *pbuf_ptr, size_t pbuf_len
);

size_t el_rattle_render_plan_opt(
    size_t m,
    size_t n,
    const uint8_t *pkinds_ptr, size_t pkinds_len,
    const size_t *poffs_ptr, size_t poffs_len,
    const size_t *plens_ptr, size_t plens_len,
    const size_t *pdyn_ptr, size_t pdyn_len,
    const uint8_t *pbuf_ptr, size_t pbuf_len,
    const uint8_t *dp_ptr, size_t dp_len,
    const size_t *doffs_ptr, size_t doffs_len,
    const size_t *dlens_ptr, size_t dlens_len,
    const uint8_t *dbuf_ptr, size_t dbuf_len,
    uint8_t *out_ptr, size_t out_len
);
]]

local ts = ffi.new("timespec_t")
local function now_ns()
  ffi.C.clock_gettime(1, ts) -- CLOCK_MONOTONIC
  return tonumber(ts.tv_sec) * 1e9 + tonumber(ts.tv_nsec)
end

local so_path = arg[1] or "rattle_opt/build/libel_rattle.so"
local mode = arg[2] or "all"
local lib = ffi.load(so_path)

-- Minimal vim API shim when running under standalone luajit
if not _G.vim then
  local valid_wins = { [1000] = true }
  _G.vim = {
    api = {
      nvim_win_is_valid = function(win_id)
        return valid_wins[win_id] == true
      end,
      nvim_buf_get_number = function(_)
        return 1
      end,
      nvim_buf_get_name = function(_)
        return "lua/el/processor.lua"
      end,
      nvim_buf_get_option = function(_, opt)
        if opt == "filetype" then
          return "lua"
        end
        return ""
      end,
      nvim_get_current_buf = function()
        return 1
      end,
      nvim_get_current_win = function()
        return 1000
      end,
      nvim_win_get_width = function()
        return 120
      end,
      nvim_win_get_height = function()
        return 40
      end,
    },
    fn = {
      fnamemodify = function(name, _)
        return name
      end,
    },
  }
end

package.path = "lua/?.lua;lua/?/init.lua;" .. package.path
local meta = require("el.meta")
local upstream_processor = require("el.processor")

-- Candidate native-backport processor (pure Lua, mirrors our proved Rattle plan)
local candidate_processor = {}
candidate_processor.resolve = upstream_processor.resolve

function candidate_processor.new(items, window, buffer)
  local win_id = window.win_id
  local bufnr = buffer.bufnr

  -- Pre-compile coalesced plan once: adjacent static strings and invalid items
  -- (which resolve to "") collapse into single static slots.
  local out = {}
  local dyn_slots = {}
  local dyn_fns = {}
  local plan_len = 0
  local dyn_count = 0
  local static_buf = nil
  local static_n = 0

  for i = 1, #items do
    local v = items[i]
    local tv = type(v)
    if tv == "string" then
      if #v > 0 then
        if not static_buf then
          static_buf = { v }
          static_n = 1
        else
          static_n = static_n + 1
          static_buf[static_n] = v
        end
      end
    elseif tv == "function" then
      if static_n > 0 then
        plan_len = plan_len + 1
        out[plan_len] = static_n == 1 and static_buf[1] or table.concat(static_buf, "", 1, static_n)
        static_buf = nil
        static_n = 0
      end
      plan_len = plan_len + 1
      out[plan_len] = ""
      dyn_count = dyn_count + 1
      dyn_slots[dyn_count] = plan_len
      dyn_fns[dyn_count] = v
    end
    -- Invalid (non-string, non-function) items resolve to "", contributing no bytes.
  end

  if static_n > 0 then
    plan_len = plan_len + 1
    out[plan_len] = static_n == 1 and static_buf[1] or table.concat(static_buf, "", 1, static_n)
  end

  -- Fast path: pure-static statusline (0 dynamic functions)
  if dyn_count == 0 then
    local static_result = plan_len == 0 and "" or out[1]
    return function()
      if not vim.api.nvim_win_is_valid(win_id) then
        return
      end
      return static_result
    end
  end

  local nvim_win_is_valid = vim.api.nvim_win_is_valid
  local Buffer = meta.Buffer
  local tconcat = table.concat

  return function()
    if not nvim_win_is_valid(win_id) then
      return
    end

    local buf = Buffer:new(bufnr)
    local waiting = nil
    local waiting_n = 0
    local effects = nil
    local has_nil = false

    for d = 1, dyn_count do
      local slot = dyn_slots[d]
      local ok, result, effect = pcall(dyn_fns[d], window, buf)
      if not ok then
        out[slot] = ""
      elseif type(result) == "thread" then
        out[slot] = nil
        waiting_n = waiting_n + 1
        if not waiting then
          waiting = {}
        end
        waiting[waiting_n] = {
          index = slot,
          thread = result,
          effect = effect,
        }
      else
        out[slot] = result
        if result == nil then
          has_nil = true
        end
        if effect then
          if not effects then
            effects = {}
          end
          effects[slot] = effect
        end
      end
    end

    if waiting_n > 0 then
      local completed = 0
      local start = os.time()
      while start + 2 > os.time() do
        if waiting_n == completed then
          break
        end
        for i = 1, waiting_n do
          local wait_val = waiting[i]
          if wait_val ~= nil then
            local index, thread = wait_val.index, wait_val.thread
            local _, res = coroutine.resume(thread, window, buf)
            if coroutine.status(thread) == "dead" then
              out[index] = res
              if res == nil then
                has_nil = true
              end
              completed = completed + 1
              waiting[i] = nil
            end
          end
        end
      end
      if completed < waiting_n then
        has_nil = true
      end
    end

    if not effects and not has_nil then
      return tconcat(out, "", 1, plan_len)
    end

    local final = {}
    local final_n = 0
    for k = 1, plan_len do
      local v = out[k]
      if v == nil then
        break
      end
      if effects and effects[k] then
        v = effects[k](v)
      end
      if v ~= nil then
        final_n = final_n + 1
        final[final_n] = v
      end
    end

    return tconcat(final, "", 1, final_n)
  end
end

-- Helper to pack an item list + dynamic results into Rattle FFI buffers
local function pack_rattle_case(items, window, buffer)
  local n = #items
  local kinds = ffi.new("uint8_t[?]", n > 0 and n or 1)
  local soffs = ffi.new("size_t[?]", n > 0 and n or 1)
  local slens = ffi.new("size_t[?]", n > 0 and n or 1)
  local dp = ffi.new("uint8_t[?]", n > 0 and n or 1)
  local doffs = ffi.new("size_t[?]", n > 0 and n or 1)
  local dlens = ffi.new("size_t[?]", n > 0 and n or 1)

  local s_chunks, s_total = {}, 0
  local d_chunks, d_total = {}, 0
  local buf = meta.Buffer:new(buffer.bufnr)

  for i = 1, n do
    local v = items[i]
    local tv = type(v)
    if tv == "string" then
      kinds[i - 1] = 0
      soffs[i - 1] = s_total
      slens[i - 1] = #v
      s_chunks[#s_chunks + 1] = v
      s_total = s_total + #v
    elseif tv == "function" then
      kinds[i - 1] = 1
      local ok, res = pcall(v, window, buf)
      if not ok then
        dp[i - 1] = 1
        doffs[i - 1] = d_total
        dlens[i - 1] = 0
      elseif res == nil then
        dp[i - 1] = 0
        doffs[i - 1] = 0
        dlens[i - 1] = 0
      else
        local s = tostring(res)
        dp[i - 1] = 1
        doffs[i - 1] = d_total
        dlens[i - 1] = #s
        d_chunks[#d_chunks + 1] = s
        d_total = d_total + #s
      end
    else
      kinds[i - 1] = 2
    end
  end

  local s_str = table.concat(s_chunks)
  local d_str = table.concat(d_chunks)
  local sbuf = ffi.new("uint8_t[?]", s_total > 0 and s_total or 1)
  local dbuf = ffi.new("uint8_t[?]", d_total > 0 and d_total or 1)
  if s_total > 0 then ffi.copy(sbuf, s_str, s_total) end
  if d_total > 0 then ffi.copy(dbuf, d_str, d_total) end

  local out_cap = s_total + d_total + 1
  return {
    n = n,
    kinds = kinds,
    soffs = soffs,
    slens = slens,
    sbuf = sbuf,
    s_total = s_total,
    dp = dp,
    doffs = doffs,
    dlens = dlens,
    dbuf = dbuf,
    d_total = d_total,
    out_cap = out_cap,
    pkinds = ffi.new("uint8_t[?]", n > 0 and n or 1),
    poffs = ffi.new("size_t[?]", n > 0 and n or 1),
    plens = ffi.new("size_t[?]", n > 0 and n or 1),
    pdyn = ffi.new("size_t[?]", n > 0 and n or 1),
    pbuf = ffi.new("uint8_t[?]", s_total > 0 and s_total or 1),
    out_base = ffi.new("uint8_t[?]", out_cap),
    out_opt = ffi.new("uint8_t[?]", out_cap),
  }
end

local function eval_rattle(c)
  local nb = tonumber(lib.el_rattle_render_items_base(
    c.n,
    c.kinds, c.n, c.soffs, c.n, c.slens, c.n, c.sbuf, c.s_total,
    c.dp, c.n, c.doffs, c.n, c.dlens, c.n, c.dbuf, c.d_total,
    c.out_base, c.out_cap
  ))
  local m = tonumber(lib.el_rattle_compile_plan_opt(
    c.n,
    c.kinds, c.n, c.soffs, c.n, c.slens, c.n, c.sbuf, c.s_total,
    c.pkinds, c.n, c.poffs, c.n, c.plens, c.n, c.pdyn, c.n, c.pbuf, c.s_total
  ))
  local no = tonumber(lib.el_rattle_render_plan_opt(
    m, c.n,
    c.pkinds, c.n, c.poffs, c.n, c.plens, c.n, c.pdyn, c.n, c.pbuf, c.s_total,
    c.dp, c.n, c.doffs, c.n, c.dlens, c.n, c.dbuf, c.d_total,
    c.out_opt, c.out_cap
  ))
  return ffi.string(c.out_base, nb), ffi.string(c.out_opt, no), m
end

-- Build realistic default_statusline_generator-shaped items (flattened)
local function make_default_items()
  return {
    function(win, _) return win.is_active and "%#ElNormal#[Normal]%*" or "%#ElNormalInactive#[Normal]%*" end,
    "%=",
    function(_, buf) return buf.name == "" and "[No Name]" or buf.name end,
    "%(",
    " ",
    "%m",
    "%)",
    "%=",
    function(_, _) return "" end,
    function(_, _) return "" end,
    function(_, _) return "[+12, ~1, -3]" end,
    "[",
    "%l",
    " : ",
    "%c",
    "]",
    "%(",
    "[",
    "%H",
    "%R",
    "]",
    "%)",
    "%y",
  }
end

local win = meta.Window:new(1000)
local buf = meta.Buffer:new(1)

-- 1. Parity Suite
local side_effect_count = 0
local parity_cases = {
  { name = "default_statusline_23_items", items = make_default_items(), rattle = true },
  { name = "pure_static_12_items", items = { "[", "%l", ":", "%c", "]", " ", "%(", "[", "%H", "%R", "]", "%)" }, rattle = true },
  { name = "empty_items", items = {}, rattle = true },
  { name = "invalid_items_mixed", items = { "A", 42, true, "B", function() return "D" end, {}, "C" }, rattle = true },
  { name = "error_throwing_fn", items = { "pre-", function() error("boom") end, "-post" }, rattle = true },
  {
    name = "nil_truncation_with_side_effect",
    items = {
      "A",
      "B",
      function() return nil end,
      function() side_effect_count = side_effect_count + 1; return "LATER" end,
      "C",
    },
    rattle = true,
  },
  {
    name = "all_dynamic_5_items",
    items = {
      function() return "1" end,
      function() return "2" end,
      function() return "3" end,
      function() return "4" end,
      function() return "5" end,
    },
    rattle = true,
  },
  {
    name = "coroutine_multi_yield",
    items = {
      "head:",
      function()
        return coroutine.create(function()
          coroutine.yield("step1")
          return "done"
        end)
      end,
      ":tail",
    },
    rattle = false,
  },
  {
    name = "effect_truncation",
    items = {
      "[",
      function()
        return "very_long_filename.lua", function(s) return string.sub(s, 1, 8) .. "..." end
      end,
      "]",
    },
    rattle = false,
  },
  {
    name = "effect_returning_nil",
    items = {
      "A",
      function() return "X", function(_) return nil end end,
      "B",
    },
    rattle = false,
  },
}

print("=== PARITY VERIFICATION ===")
for _, tc in ipairs(parity_cases) do
  local up_fn = upstream_processor.new(tc.items, win, buf)
  local cand_fn = candidate_processor.new(tc.items, win, buf)

  side_effect_count = 0
  local up_res = up_fn()
  local up_se = side_effect_count

  side_effect_count = 0
  local cand_res = cand_fn()
  local cand_se = side_effect_count

  assert(up_res == cand_res, string.format("FAIL [%s] up=%q cand=%q", tc.name, tostring(up_res), tostring(cand_res)))
  assert(up_se == cand_se, string.format("FAIL [%s] side effects up=%d cand=%d", tc.name, up_se, cand_se))

  if tc.rattle then
    local packed = pack_rattle_case(tc.items, win, buf)
    local rb, ro, m = eval_rattle(packed)
    assert(rb == ro, string.format("FAIL [%s] rattle_base=%q rattle_opt=%q", tc.name, rb, ro))
    assert(up_res == rb, string.format("FAIL [%s] up=%q rattle_base=%q", tc.name, tostring(up_res), rb))
    print(string.format("  PASS %-32s (items=%2d -> plan=%2d, bytes=%d)", tc.name, #tc.items, m, #up_res))
  else
    print(string.format("  PASS %-32s (items=%2d, bytes=%d, lua-only)", tc.name, #tc.items, #up_res))
  end
end

-- Invalid window check
local bad_win = meta.Window:new(9999)
assert(upstream_processor.new(make_default_items(), bad_win, buf)() == nil)
assert(candidate_processor.new(make_default_items(), bad_win, buf)() == nil)
assert(candidate_processor.new({ "static" }, bad_win, buf)() == nil)
print("  PASS invalid_window_returns_nil")

if mode == "parity" then
  os.exit(0)
end

-- 2. Pinned Benchmark (30 interleaved rounds after warmup)
local function median(t)
  table.sort(t)
  local n = #t
  if n % 2 == 1 then
    return t[(n + 1) / 2]
  else
    return 0.5 * (t[n / 2] + t[n / 2 + 1])
  end
end

local function bench_workload(label, items, iters, rounds)
  local up_fn = upstream_processor.new(items, win, buf)
  local cand_fn = candidate_processor.new(items, win, buf)
  local c = pack_rattle_case(items, win, buf)
  local m = tonumber(lib.el_rattle_compile_plan_opt(
    c.n,
    c.kinds, c.n, c.soffs, c.n, c.slens, c.n, c.sbuf, c.s_total,
    c.pkinds, c.n, c.poffs, c.n, c.plens, c.n, c.pdyn, c.n, c.pbuf, c.s_total
  ))

  -- Verify all arms agree before timing
  local ref = up_fn()
  assert(cand_fn() == ref)

  -- Warmup
  for _ = 1, 2000 do
    up_fn()
    cand_fn()
    lib.el_rattle_render_items_base(
      c.n, c.kinds, c.n, c.soffs, c.n, c.slens, c.n, c.sbuf, c.s_total,
      c.dp, c.n, c.doffs, c.n, c.dlens, c.n, c.dbuf, c.d_total,
      c.out_base, c.out_cap
    )
    lib.el_rattle_render_plan_opt(
      m, c.n, c.pkinds, c.n, c.poffs, c.n, c.plens, c.n, c.pdyn, c.n, c.pbuf, c.s_total,
      c.dp, c.n, c.doffs, c.n, c.dlens, c.n, c.dbuf, c.d_total,
      c.out_opt, c.out_cap
    )
  end

  local t_up, t_cand, t_rb, t_ro = {}, {}, {}, {}
  local sink = 0
  for r = 1, rounds do
    local t0 = now_ns()
    for _ = 1, iters do sink = sink + #up_fn() end
    t_up[r] = (now_ns() - t0) / iters

    t0 = now_ns()
    for _ = 1, iters do sink = sink + #cand_fn() end
    t_cand[r] = (now_ns() - t0) / iters

    t0 = now_ns()
    for _ = 1, iters do
      sink = sink + tonumber(lib.el_rattle_render_items_base(
        c.n, c.kinds, c.n, c.soffs, c.n, c.slens, c.n, c.sbuf, c.s_total,
        c.dp, c.n, c.doffs, c.n, c.dlens, c.n, c.dbuf, c.d_total,
        c.out_base, c.out_cap
      ))
    end
    t_rb[r] = (now_ns() - t0) / iters

    t0 = now_ns()
    for _ = 1, iters do
      sink = sink + tonumber(lib.el_rattle_render_plan_opt(
        m, c.n, c.pkinds, c.n, c.poffs, c.n, c.plens, c.n, c.pdyn, c.n, c.pbuf, c.s_total,
        c.dp, c.n, c.doffs, c.n, c.dlens, c.n, c.dbuf, c.d_total,
        c.out_opt, c.out_cap
      ))
    end
    t_ro[r] = (now_ns() - t0) / iters
  end

  local m_up = median(t_up)
  local m_cand = median(t_cand)
  local m_rb = median(t_rb)
  local m_ro = median(t_ro)
  print(string.format(
    "%-26s | items=%2d->%2d | upstream=%7.1f ns | backport=%7.1f ns (%5.2fx) | rattle_base=%6.1f ns | rattle_opt=%6.1f ns (%4.2fx) | sink=%d",
    label, #items, m, m_up, m_cand, m_up / m_cand, m_rb, m_ro, m_rb / m_ro, sink
  ))
end

print("\n=== PINNED CPU-0 BENCHMARK (30 interleaved rounds, ns/redraw) ===")
bench_workload("default_statusline_23", make_default_items(), 20000, 30)
bench_workload("pure_static_12", { "[", "%l", ":", "%c", "]", " ", "%(", "[", "%H", "%R", "]", "%)" }, 20000, 30)
bench_workload("all_dynamic_5", {
  function() return "[N]" end,
  function(_, b) return b.name end,
  function() return "main" end,
  function() return "E:0" end,
  function() return "lua" end,
}, 20000, 30)
