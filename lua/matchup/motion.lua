--- Motions (`%`, `g%`, `[%`, `]%`, `z%`) and text objects (`i%`, `a%`).
local api = vim.api
local engine = require('matchup.engine')

local M = {}

---@class matchup.MotionConfig
---@field quotes boolean Match quote pairs (default false)
---@field max_lines integer Max scope span in lines (default 2000)

local cfg = {
  quotes = false,
  max_lines = 2000,
}

---@param opts? table
function M.setup(opts)
  if opts then
    cfg = vim.tbl_extend('force', cfg, opts)
  end
end

--- Convert exclusive end (er, ec) to inclusive last-character (row, col) for cursor placement.
---@param bufnr integer
---@param er integer 0-indexed
---@param ec integer 0-indexed exclusive byte col
---@return integer, integer
local function inclusive_end(bufnr, er, ec)
  local line = api.nvim_buf_get_lines(bufnr, er, er + 1, false)[1] or ''
  if #line == 0 then
    return er, 0
  end
  local col = math.min(math.max(0, ec - 1), #line - 1)
  -- Step back to start of UTF-8 character if `col` landed on a continuation byte.
  while col > 0 do
    local b = line:byte(col + 1)
    if b < 0x80 or b >= 0xC0 then
      break
    end
    col = col - 1
  end
  return er, col
end

--- Position selection in Visual or Operator-pending mode from (sr, sc) to (er, ec) inclusive.
---@param sr integer 0-indexed
---@param sc integer 0-indexed
---@param er integer 0-indexed
---@param ec integer 0-indexed inclusive
---@param is_op boolean
local function select_range(sr, sc, er, ec, is_op)
  if is_op then
    vim.cmd('normal! v')
  else
    local m = api.nvim_get_mode().mode
    if m == 'V' or m == '\22' then
      -- Switch Visual-Line / Visual-Block to charwise visual so exact column ranges work.
      vim.cmd('normal! v')
    end
  end
  api.nvim_win_set_cursor(0, { sr + 1, sc })
  vim.cmd('normal! o')
  api.nvim_win_set_cursor(0, { er + 1, ec })
end

--- Compare two 0-indexed positions.
local function pos_lt(r1, c1, r2, c2)
  return r1 < r2 or (r1 == r2 and c1 < c2)
end

--- Jump to matching delimiter (`%` forward, `g%` backward).
---@param forward boolean
---@param mode 'n'|'x'|'o'
function M.percent(forward, mode)
  local count = vim.v.count
  -- Standard Vim: `{count}%` jumps to {count}% of the file.
  if forward and count > 0 then
    vim.cmd('normal! ' .. count .. '%')
    return
  end

  local bufnr = api.nvim_get_current_buf()
  local cur = api.nvim_win_get_cursor(0)
  local row, col = cur[1] - 1, cur[2]

  local res = engine.find_at(bufnr, row, col, {
    scan_line = true,
    quotes = cfg.quotes,
    max_lines = cfg.max_lines,
  })
  if not res or #res.tokens < 2 then
    return
  end

  local n = #res.tokens
  local target_idx = forward and ((res.idx % n) + 1) or (((res.idx - 2) % n) + 1)
  local from_tok = res.tokens[res.idx]
  local to_tok = res.tokens[target_idx]
  if not from_tok or not to_tok then
    return
  end

  if mode == 'n' then
    -- Save jumplist mark before moving.
    vim.cmd("normal! m'")
    api.nvim_win_set_cursor(0, { to_tok.sr + 1, to_tok.sc })
  elseif mode == 'x' then
    local moving_fwd = pos_lt(from_tok.sr, from_tok.sc, to_tok.sr, to_tok.sc)
    if moving_fwd then
      local er, ec = inclusive_end(bufnr, to_tok.er, to_tok.ec)
      api.nvim_win_set_cursor(0, { er + 1, ec })
    else
      api.nvim_win_set_cursor(0, { to_tok.sr + 1, to_tok.sc })
    end
  else
    local moving_fwd = pos_lt(from_tok.sr, from_tok.sc, to_tok.sr, to_tok.sc)
    if moving_fwd then
      local er, ec = inclusive_end(bufnr, to_tok.er, to_tok.ec)
      select_range(row, col, er, ec, true)
    else
      local er, ec = inclusive_end(bufnr, from_tok.er, from_tok.ec)
      select_range(to_tok.sr, to_tok.sc, er, ec, true)
    end
  end
end

--- Jump to enclosing scope's open (`[%`) or close (`]%`).
---@param to_close boolean
---@param mode 'n'|'x'|'o'
function M.enclosing(to_close, mode)
  local count = vim.v.count1
  local bufnr = api.nvim_get_current_buf()
  local cur = api.nvim_win_get_cursor(0)
  local row, col = cur[1] - 1, cur[2]

  local res = engine.find_enclosing(bufnr, row, col, count, {
    strict = true,
    quotes = cfg.quotes,
    max_lines = cfg.max_lines,
  })
  if not res or #res.tokens < 2 then
    return
  end

  local tok = to_close and res.tokens[#res.tokens] or res.tokens[1]
  if mode == 'n' then
    vim.cmd("normal! m'")
    api.nvim_win_set_cursor(0, { tok.sr + 1, tok.sc })
  elseif mode == 'x' then
    if to_close then
      local er, ec = inclusive_end(bufnr, tok.er, tok.ec)
      api.nvim_win_set_cursor(0, { er + 1, ec })
    else
      api.nvim_win_set_cursor(0, { tok.sr + 1, tok.sc })
    end
  else
    if to_close then
      local er, ec = inclusive_end(bufnr, tok.er, tok.ec)
      select_range(row, col, er, ec, true)
    else
      select_range(tok.sr, tok.sc, row, col, true)
    end
  end
end

--- Jump inside the nearest enclosing block (`z%`).
function M.inside()
  local bufnr = api.nvim_get_current_buf()
  local cur = api.nvim_win_get_cursor(0)
  local row, col = cur[1] - 1, cur[2]

  local res = engine.find_enclosing(bufnr, row, col, 1, {
    strict = false,
    quotes = cfg.quotes,
    max_lines = cfg.max_lines,
  })
  if not res or #res.tokens < 2 then
    return
  end
  local open_t = res.tokens[1]
  vim.cmd("normal! m'")
  local line = api.nvim_buf_get_lines(bufnr, open_t.er, open_t.er + 1, false)[1] or ''
  if open_t.ec < #line then
    api.nvim_win_set_cursor(0, { open_t.er + 1, open_t.ec })
  else
    local next_row = math.min(api.nvim_buf_line_count(bufnr) - 1, open_t.er + 1)
    local next_line = api.nvim_buf_get_lines(bufnr, next_row, next_row + 1, false)[1] or ''
    local _, indent = next_line:find('^%s*')
    api.nvim_win_set_cursor(0, { next_row + 1, indent or 0 })
  end
end

--- Text objects `i%` (inner) and `a%` (around) for Visual and Operator-pending modes.
---@param inner boolean
---@param mode 'x'|'o'
function M.textobject(inner, mode)
  local count = vim.v.count1
  local bufnr = api.nvim_get_current_buf()
  local cur = api.nvim_win_get_cursor(0)
  local row, col = cur[1] - 1, cur[2]

  local res = engine.find_enclosing(bufnr, row, col, count, {
    strict = false,
    quotes = cfg.quotes,
    max_lines = cfg.max_lines,
  })
  if not res or #res.tokens < 2 then
    return
  end

  local open_t = res.tokens[1]
  local close_t = res.tokens[#res.tokens]
  local is_op = (mode == 'o')

  if not inner then
    local er, ec = inclusive_end(bufnr, close_t.er, close_t.ec)
    select_range(open_t.sr, open_t.sc, er, ec, is_op)
    return
  end

  -- Inner (`i%`): strictly between end of open_t and start of close_t.
  local sr, sc = open_t.er, open_t.ec
  local er, ec = close_t.sr, close_t.sc

  -- Empty interior (e.g. `{}` or `()`).
  if sr == er and sc >= ec then
    return
  end

  if sr < er then
    -- Multiline block: if nothing follows `open_t` on its line, start at next line;
    -- if only whitespace precedes `close_t` on its line, end at end of previous line.
    local open_line = api.nvim_buf_get_lines(bufnr, sr, sr + 1, false)[1] or ''
    if open_line:sub(sc + 1):match('^%s*$') then
      sr = sr + 1
      sc = 0
    end
    local close_line = api.nvim_buf_get_lines(bufnr, er, er + 1, false)[1] or ''
    if close_line:sub(1, ec):match('^%s*$') then
      er = er - 1
      local prev_line = api.nvim_buf_get_lines(bufnr, er, er + 1, false)[1] or ''
      ec = math.max(0, #prev_line - 1)
    else
      er, ec = inclusive_end(bufnr, er, ec)
    end
    if pos_lt(er, ec, sr, sc) then
      return
    end
    select_range(sr, sc, er, ec, is_op)
  else
    -- Single-line block.
    er, ec = inclusive_end(bufnr, er, ec)
    if pos_lt(er, ec, sr, sc) then
      return
    end
    select_range(sr, sc, er, ec, is_op)
  end
end

return M
