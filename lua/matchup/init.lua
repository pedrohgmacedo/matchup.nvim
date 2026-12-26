--- matchup.nvim: Fast, Neovim-0.13-native Treesitter delimiter matching & highlighting.
local api = vim.api
local highlight = require('matchup.highlight')
local motion = require('matchup.motion')

local M = {}

local augroup = nil ---@type integer?
local initialized = false

---@class matchup.Config
---@field highlight? boolean|matchup.HighlightConfig
---@field keymaps? boolean
---@field quotes? boolean
---@field max_lines? integer

local defaults = {
  highlight = {
    enabled = true,
    delay = 50,
    hl_group = 'MatchParen',
    priority = 110,
    max_lines = 500,
  },
  keymaps = true,
  quotes = false,
  max_lines = 2000,
}

local function setup_keymaps()
  local map = vim.keymap.set
  local o = { silent = true }

  -- % and g%
  map('n', '%', function() motion.percent(true, 'n') end, vim.tbl_extend('force', o, { desc = 'Matchup: next delimiter' }))
  map('x', '%', function() motion.percent(true, 'x') end, vim.tbl_extend('force', o, { desc = 'Matchup: next delimiter' }))
  map('o', '%', function() motion.percent(true, 'o') end, vim.tbl_extend('force', o, { desc = 'Matchup: next delimiter' }))

  map('n', 'g%', function() motion.percent(false, 'n') end, vim.tbl_extend('force', o, { desc = 'Matchup: prev delimiter' }))
  map('x', 'g%', function() motion.percent(false, 'x') end, vim.tbl_extend('force', o, { desc = 'Matchup: prev delimiter' }))
  map('o', 'g%', function() motion.percent(false, 'o') end, vim.tbl_extend('force', o, { desc = 'Matchup: prev delimiter' }))

  -- [% and ]%
  map('n', '[%', function() motion.enclosing(false, 'n') end, vim.tbl_extend('force', o, { desc = 'Matchup: enclosing open' }))
  map('x', '[%', function() motion.enclosing(false, 'x') end, vim.tbl_extend('force', o, { desc = 'Matchup: enclosing open' }))
  map('o', '[%', function() motion.enclosing(false, 'o') end, vim.tbl_extend('force', o, { desc = 'Matchup: enclosing open' }))

  map('n', ']%', function() motion.enclosing(true, 'n') end, vim.tbl_extend('force', o, { desc = 'Matchup: enclosing close' }))
  map('x', ']%', function() motion.enclosing(true, 'x') end, vim.tbl_extend('force', o, { desc = 'Matchup: enclosing close' }))
  map('o', ']%', function() motion.enclosing(true, 'o') end, vim.tbl_extend('force', o, { desc = 'Matchup: enclosing close' }))

  -- z%
  map({ 'n', 'x' }, 'z%', function() motion.inside() end, vim.tbl_extend('force', o, { desc = 'Matchup: jump inside block' }))

  -- i% and a%
  map('x', 'i%', function() motion.textobject(true, 'x') end, vim.tbl_extend('force', o, { desc = 'Matchup: inner block' }))
  map('o', 'i%', function() motion.textobject(true, 'o') end, vim.tbl_extend('force', o, { desc = 'Matchup: inner block' }))
  map('x', 'a%', function() motion.textobject(false, 'x') end, vim.tbl_extend('force', o, { desc = 'Matchup: around block' }))
  map('o', 'a%', function() motion.textobject(false, 'o') end, vim.tbl_extend('force', o, { desc = 'Matchup: around block' }))
end

local function setup_autocmds()
  augroup = api.nvim_create_augroup('MatchupNvim', { clear = true })

  api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI', 'TextChanged', 'TextChangedI', 'BufEnter', 'WinEnter' }, {
    group = augroup,
    callback = function()
      highlight.schedule()
    end,
  })

  api.nvim_create_autocmd({ 'WinLeave', 'BufLeave' }, {
    group = augroup,
    callback = function()
      highlight.stop()
    end,
  })
end

---@param opts? matchup.Config
function M.setup(opts)
  local cfg = vim.tbl_deep_extend('force', {}, defaults, opts or {})
  initialized = true

  -- Disable Neovim's built-in matchparen (which runs synchronously on CursorMoved).
  vim.g.loaded_matchparen = 1
  if vim.fn.exists('#matchparen') == 1 then
    pcall(vim.cmd, 'NoMatchParen')
  end

  motion.setup({
    quotes = cfg.quotes,
    max_lines = cfg.max_lines,
  })

  if cfg.keymaps then
    setup_keymaps()
  end

  local hl = cfg.highlight
  if hl == false or (type(hl) == 'table' and hl.enabled == false) then
    highlight.disable()
    if augroup then
      api.nvim_del_augroup_by_id(augroup)
      augroup = nil
    end
  else
    local hl_opts = type(hl) == 'table' and hl or {}
    hl_opts.quotes = cfg.quotes
    highlight.setup(hl_opts)
    setup_autocmds()
  end
end

function M._is_initialized()
  return initialized
end

return M
