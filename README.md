# matchup.nvim

Fast, zero-scroll-overhead Neovim (>= 0.12/0.13) Treesitter delimiter matching and `MatchParen` highlighting.

Replaces `andymass/vim-matchup` (~5,700 LOC of Vimscript + uncached 1,000-line `CursorMoved` queries) with pure Lua (~1,300 LOC across 4 modules), while reusing upstream's 41 `queries/*/matchup.scm` query files.

## Design
- **0.00 ms scrolling cost:** `CursorMoved` only resets a single `vim.uv` debounce timer (default `50 ms`) and clears stale extmarks at most once. No Treesitter work ever runs during active scrolling.
- **O(1-line) lookup + scope-local matching:** Queries only `[cursor_row, cursor_row + 1)` to hit-test and locate the enclosing `@scope.<id>`, then queries *only* that scope node (cached by `changedtick`).
- **Syntax-aware bracket fallback:** Handles `()`, `[]`, `{}` everywhere — via O(siblings) Treesitter AST lookup when parsed, or a bounded pure-Lua scan in plain text/strings/comments.
- **Extmarks only:** Uses `nvim_buf_set_extmark` (`MatchParen`), never `matchaddpos()`, and disables built-in `matchparen`.

## Keymaps
- `%` / `g%` — cycle forward/backward through matching delimiters (`open → mid → close`), in Normal, Visual, and Operator-pending modes (`d%`, `y%`, `c%`). Numeric counts (`50%`) keep native percentage-of-file jump.
- `[%` / `]%` — jump to enclosing block's open/close (supports counts, e.g. `2[%`).
- `z%` — jump inside the nearest enclosing block.
- `i%` / `a%` — inner / around matching block text objects (`di%`, `va%`, `ca%`).

## Usage
Works out of the box with zero config, or customize via:
```lua
require('matchup').setup({
  highlight = {
    enabled = true,
    delay = 50,         -- debounce ms
    hl_group = 'MatchParen',
    max_lines = 500,
  },
  keymaps = true,
  quotes = false,       -- set true to also match quote pairs
  max_lines = 2000,
})
```

## Syncing Upstream Queries
```sh
make sync-queries
```
Runs `scripts/sync_queries.py`: pulls `after/queries/*/matchup.scm` from `andymass/vim-matchup` (sparse shallow clone), records the synced commit SHA in `queries/.upstream-rev`, reapplies `scripts/query-fixes.patch`, and runs `make test`.

## Tests
```sh
make test
```

## License
MIT License — see [LICENSE](LICENSE). Treesitter queries under `queries/*/matchup.scm` are synced from [andymass/vim-matchup](https://github.com/andymass/vim-matchup) (MIT).
