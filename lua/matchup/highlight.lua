--- Zero-scroll-overhead debounced extmark MatchParen highlighting.
local api = vim.api
local uv = vim.uv
local engine = require('matchup.engine')

local M = {}

local ns = api.nvim_create_namespace('matchup_hl')
local timer = nil ---@type uv.uv_timer_t?
local active_buf = nil ---@type integer?
local has_hl = false
local enabled = true

---@class matchup.HighlightOpts
---@field enabled? boolean Enable MatchParen highlighting (default true)
---@field delay? integer Debounce delay in ms (default 50)
---@field hl_group? string Highlight group (default 'MatchParen')
---@field priority? integer Extmark priority (default 110)
---@field max_lines? integer Max scope span to highlight (default 500)
---@field quotes? boolean Highlight quotes (default false)

---@class matchup.HighlightConfig
---@field delay integer Debounce delay in ms (default 50)
---@field hl_group string Highlight group (default 'MatchParen')
---@field priority integer Extmark priority (default 110)
---@field max_lines integer Max scope span to highlight (default 500)
---@field quotes boolean Highlight quotes (default false)

---@type matchup.HighlightConfig
local cfg = {
  delay = 50,
  hl_group = 'MatchParen',
  priority = 110,
  max_lines = 500,
  quotes = false,
}

function M.clear()
  if not has_hl then
    return
  end
  if active_buf and api.nvim_buf_is_valid(active_buf) then
    api.nvim_buf_clear_namespace(active_buf, ns, 0, -1)
  end
  active_buf = nil
  has_hl = false
end

local function refresh_now()
  if not enabled then
    return
  end
  local mode = api.nvim_get_mode().mode
  -- Skip during operator-pending, command-line, terminal, or select modes.
  local m1 = mode:sub(1, 1)
  if m1 ~= 'n' and m1 ~= 'i' and m1 ~= 'v' and m1 ~= 'V' and m1 ~= '\22' then
    M.clear()
    return
  end

  local bufnr = api.nvim_get_current_buf()
  if not api.nvim_buf_is_valid(bufnr) or vim.bo[bufnr].buftype == 'terminal' then
    M.clear()
    return
  end

  local pos = api.nvim_win_get_cursor(0)
  local row = pos[1] - 1
  local col = pos[2]

  -- In Insert mode, vim's MatchParen checks char before cursor too.
  local res = engine.find_at(bufnr, row, col, {
    scan_line = false,
    quotes = cfg.quotes,
    max_lines = cfg.max_lines,
  })
  if not res and m1 == 'i' and col > 0 then
    res = engine.find_at(bufnr, row, col - 1, {
      scan_line = false,
      quotes = cfg.quotes,
      max_lines = cfg.max_lines,
    })
  end

  M.clear()
  if not res or #res.tokens < 2 then
    return
  end

  -- Only place extmarks on visible lines to avoid unnecessary off-screen work.
  local top_row = vim.fn.line('w0') - 1
  local bot_row = vim.fn.line('w$') - 1
  local placed = false
  for _, tok in ipairs(res.tokens) do
    if tok.er >= top_row and tok.sr <= bot_row then
      local ok = pcall(api.nvim_buf_set_extmark, bufnr, ns, tok.sr, tok.sc, {
        end_row = tok.er,
        end_col = tok.ec,
        hl_group = cfg.hl_group,
        priority = cfg.priority,
      })
      if ok then
        placed = true
      end
    end
  end

  if placed then
    active_buf = bufnr
    has_hl = true
  end
end

function M.schedule()
  if not enabled then
    return
  end
  -- Clear stale highlight once (no-op on subsequent scroll ticks when has_hl is false!).
  if has_hl then
    M.clear()
  end
  if not timer then
    timer = assert(uv.new_timer())
  end
  timer:stop()
  if cfg.delay <= 0 then
    refresh_now()
  else
    timer:start(cfg.delay, 0, vim.schedule_wrap(refresh_now))
  end
end

function M.stop()
  if timer then
    timer:stop()
  end
  M.clear()
end

---@param opts? matchup.HighlightOpts
function M.setup(opts)
  if opts then
    cfg = vim.tbl_extend('force', cfg, opts)
  end
  enabled = true
end

function M.disable()
  enabled = false
  M.stop()
end

function M.enable()
  enabled = true
  M.schedule()
end

--- Synchronous refresh helper for tests.
M._refresh_now = refresh_now
M._ns = ns

return M
