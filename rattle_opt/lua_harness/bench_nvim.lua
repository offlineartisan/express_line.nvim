-- Real Neovim headless pinned CPU-0 benchmark for express_line.nvim
-- Measures real vim.api.nvim_win_is_valid, vim.api.nvim_buf_get_name,
-- vim.api.nvim_get_mode, el.meta.Window/Buffer, and processor.new().

local uv = vim.uv or vim.loop
local meta = require("el.meta")
local upstream_processor = require("el.processor")
local builtin = require("el.builtin")
local sections = require("el.sections")
local extensions = require("el.extensions")

-- Load candidate_processor via the same helper (or from passed path)
local cand_path = _G._el_cand_processor_path
local candidate_processor
if cand_path then
  candidate_processor = dofile(cand_path)
else
  -- Inline identical candidate when running from rattle-opt before branch switch
  candidate_processor = {}
  candidate_processor.resolve = upstream_processor.resolve
  function candidate_processor.new(items, window, buffer)
    local win_id = window.win_id
    local bufnr = buffer.bufnr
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
    end

    if static_n > 0 then
      plan_len = plan_len + 1
      out[plan_len] = static_n == 1 and static_buf[1] or table.concat(static_buf, "", 1, static_n)
    end

    if dyn_count == 0 then
      local static_result = plan_len == 0 and "" or out[1]
      local nvim_win_is_valid = vim.api.nvim_win_is_valid
      return function()
        if not nvim_win_is_valid(win_id) then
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
end

local function median(t)
  table.sort(t)
  local n = #t
  if n % 2 == 1 then
    return t[(n + 1) / 2]
  end
  return 0.5 * (t[n / 2] + t[n / 2 + 1])
end

local win_id = vim.api.nvim_get_current_win()
local bufnr = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_name(bufnr, "lua/el/processor.lua")
local win = meta.Window:new(win_id)
local buf = meta.Buffer:new(bufnr)

-- Real default_statusline_generator items (without plenary.job git spawn)
local default_items = vim.iter({
  extensions.mode,
  sections.split,
  builtin.file,
  sections.collapse_builtin {
    " ",
    builtin.modified_flag,
  },
  sections.split,
  function() return "" end,
  function() return "" end,
  function() return "[+12, ~1, -3]" end,
  "[",
  builtin.line,
  " : ",
  builtin.column,
  "]",
  sections.collapse_builtin {
    "[",
    builtin.help_list,
    builtin.readonly_list,
    "]",
  },
  builtin.filetype,
}):flatten():totable()

local static_items = vim.iter({
  sections.split,
  "[",
  builtin.line,
  " : ",
  builtin.column,
  "]",
  sections.collapse_builtin {
    "[",
    builtin.help_list,
    builtin.readonly_list,
    "]",
  },
  builtin.filetype,
}):flatten():totable()

local dynamic_items = {
  extensions.mode,
  builtin.file,
  function() return "main" end,
  function() return "E:0 W:1" end,
  sections.maximum_width(builtin.file, 20),
}

local function bench(name, items, iters, rounds)
  local up_fn = upstream_processor.new(items, win, buf)
  local cand_fn = candidate_processor.new(items, win, buf)
  assert(up_fn() == cand_fn(), "MISMATCH in " .. name)

  for _ = 1, 500 do
    up_fn()
    cand_fn()
  end

  local t_up, t_cand = {}, {}
  local sink = 0
  for r = 1, rounds do
    local t0 = uv.hrtime()
    for _ = 1, iters do sink = sink + #up_fn() end
    t_up[r] = (uv.hrtime() - t0) / iters

    t0 = uv.hrtime()
    for _ = 1, iters do sink = sink + #cand_fn() end
    t_cand[r] = (uv.hrtime() - t0) / iters
  end

  local m_up = median(t_up)
  local m_cand = median(t_cand)
  io.stdout:write(string.format(
    "NVIM %-22s | items=%2d | upstream=%7.1f ns | backport=%7.1f ns | speedup=%6.2fx | sink=%d\n",
    name, #items, m_up, m_cand, m_up / m_cand, sink
  ))
end

bench("default_generator", default_items, 5000, 30)
bench("pure_static_builtins", static_items, 5000, 30)
bench("dynamic_with_effect", dynamic_items, 5000, 30)
