if vim.g.loaded_matchup_nvim then
  return
end
vim.g.loaded_matchup_nvim = 1

-- Prevent built-in matchparen from loading (it runs synchronously on CursorMoved).
vim.g.loaded_matchparen = 1

-- Auto-setup with defaults on VimEnter if user didn't call require('matchup').setup().
vim.api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function()
    local matchup = require('matchup')
    if not matchup._is_initialized() then
      matchup.setup()
    end
  end,
})
