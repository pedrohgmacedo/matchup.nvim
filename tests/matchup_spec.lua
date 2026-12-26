-- Headless test suite for matchup.nvim
-- Run via: make test

local api = vim.api
local uv = vim.uv

-- Ensure matchup.nvim is set up with short highlight delay for tests.
local matchup = require('matchup')
local engine = require('matchup.engine')
local highlight = require('matchup.highlight')

matchup.setup({
  highlight = { enabled = true, delay = 20 },
})

local passed = 0
local failed = 0

local function assert_eq(got, expected, msg)
  if not vim.deep_equal(got, expected) then
    error(string.format('%s: expected %s, got %s', msg or 'assert_eq', vim.inspect(expected), vim.inspect(got)), 2)
  end
end

local function assert_ok(cond, msg)
  if not cond then
    error(msg or 'assertion failed', 2)
  end
end

local function test(name, fn)
  engine.clear_cache()
  highlight.stop()
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    io.write(string.format('  PASS  %s\n', name))
  else
    failed = failed + 1
    io.write(string.format('  FAIL  %s\n        %s\n', name, tostring(err)))
  end
end

local function set_buf(ft, lines)
  vim.cmd('enew!')
  local bufnr = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].filetype = ft
  if ft ~= '' then
    pcall(vim.treesitter.start, bufnr)
  end
  return bufnr
end

local function feed(keys)
  local tc = api.nvim_replace_termcodes(keys, true, false, true)
  api.nvim_feedkeys(tc, 'tx', false)
end

local function cursor()
  return api.nvim_win_get_cursor(0)
end

io.write('Running matchup.nvim test suite...\n')

test('Lua if/elseif/else/end forward (%) and backward (g%) with nested if isolation', function()
  set_buf('lua', {
    'if a then',
    '  if b then',
    '    x()',
    '  else',
    '    y()',
    '  end',
    'elseif c then',
    '  z()',
    'else',
    '  w()',
    'end',
  })

  api.nvim_win_set_cursor(0, { 1, 0 }) -- on outer `if`
  feed('%')
  assert_eq(cursor(), { 7, 0 }, 'outer if -> elseif (skipping nested else/end!)')
  feed('%')
  assert_eq(cursor(), { 9, 0 }, 'elseif -> outer else')
  feed('%')
  assert_eq(cursor(), { 11, 0 }, 'outer else -> outer end')
  feed('%')
  assert_eq(cursor(), { 1, 0 }, 'outer end -> outer if')

  -- Reverse with g%
  feed('g%')
  assert_eq(cursor(), { 11, 0 }, 'g%: outer if -> outer end')
  feed('g%')
  assert_eq(cursor(), { 9, 0 }, 'g%: outer end -> outer else')

  -- Nested inner if
  api.nvim_win_set_cursor(0, { 2, 2 })
  feed('%')
  assert_eq(cursor(), { 4, 2 }, 'inner if -> inner else')
  feed('%')
  assert_eq(cursor(), { 6, 2 }, 'inner else -> inner end')
end)

test('Lua forward scan on line before delimiter', function()
  set_buf('lua', {
    'local f = function(x)',
    '  return x + 1',
    'end',
  })
  api.nvim_win_set_cursor(0, { 1, 0 }) -- on `local`, before `function`
  feed('%')
  assert_eq(cursor(), { 2, 2 }, 'scans forward to function -> return')
  feed('%')
  assert_eq(cursor(), { 3, 0 }, 'return -> end')
end)

test('C #ifdef/#elif/#else/#endif and bracket fallback (array [] and parens)', function()
  set_buf('c', {
    '#ifdef FOO',
    'int x = arr[1 + (2 * 3)];',
    '#elif BAR',
    'int y = 2;',
    '#else',
    'int z = 3;',
    '#endif',
  })

  api.nvim_win_set_cursor(0, { 1, 0 })
  feed('%')
  assert_eq(cursor(), { 3, 0 }, '#ifdef -> #elif')
  feed('%')
  assert_eq(cursor(), { 5, 0 }, '#elif -> #else')
  feed('%')
  assert_eq(cursor(), { 7, 0 }, '#else -> #endif')
  feed('%')
  assert_eq(cursor(), { 1, 0 }, '#endif -> #ifdef')

  -- Bracket fallback on `arr[1 + (2 * 3)]` (not in c/matchup.scm!)
  api.nvim_win_set_cursor(0, { 2, 11 }) -- on `[`
  feed('%')
  assert_eq(cursor(), { 2, 23 }, '[ -> ]')
  feed('%')
  assert_eq(cursor(), { 2, 11 }, '] -> [')

  api.nvim_win_set_cursor(0, { 2, 16 }) -- on `(`
  feed('%')
  assert_eq(cursor(), { 2, 22 }, '( -> )')
end)

test('Plain text (no TS parser) bracket matching + escaped bracket handling', function()
  set_buf('', {
    'hello (a + [b + \\(c\\)] + d) world',
  })
  api.nvim_win_set_cursor(0, { 1, 0 }) -- before `(`
  feed('%')
  assert_eq(cursor(), { 1, 26 }, 'forward scan to ( -> matching ) skipping escaped \\)')
  feed('%')
  assert_eq(cursor(), { 1, 6 }, ') -> (')
end)

test('Numeric count {N}% preserves Vim percentage-of-file jump', function()
  local lines = {}
  for i = 1, 100 do
    lines[i] = 'line ' .. i
  end
  set_buf('', lines)
  api.nvim_win_set_cursor(0, { 1, 0 })
  feed('50%')
  assert_eq(cursor()[1], 50, '50% jumps to line 50')
end)

test('Operator-pending d% forward and backward on keyword delimiters', function()
  local bufnr = set_buf('lua', {
    'before',
    'if a then',
    '  body()',
    'end',
    'after',
  })
  api.nvim_win_set_cursor(0, { 2, 0 }) -- on `if`
  feed('d%')
  assert_eq(api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'before', '', 'after' }, 'd% forward deletes full if..end')

  -- Backward d% from `end`
  bufnr = set_buf('lua', {
    'before',
    'if a then',
    '  body()',
    'end',
    'after',
  })
  api.nvim_win_set_cursor(0, { 4, 0 }) -- on `end`
  feed('d%')
  assert_eq(api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'before', '', 'after' }, 'd% backward deletes full if..end')
end)

test('Enclosing [% / ]% and text objects di% / da%', function()
  local bufnr = set_buf('lua', {
    'function foo()',
    '  if a then',
    '    bar()',
    '  end',
    'end',
  })
  api.nvim_win_set_cursor(0, { 3, 4 }) -- on `bar()`
  feed('[%')
  assert_eq(cursor(), { 2, 2 }, '[% jumps to enclosing `if`')
  feed('[%')
  assert_eq(cursor(), { 1, 0 }, 'second [% climbs to enclosing `function`')

  api.nvim_win_set_cursor(0, { 3, 4 })
  feed(']%')
  assert_eq(cursor(), { 4, 2 }, ']% jumps to enclosing `end`')

  -- da% deletes around inner `if..end`
  api.nvim_win_set_cursor(0, { 3, 4 })
  feed('da%')
  assert_eq(
    api.nvim_buf_get_lines(bufnr, 0, -1, false),
    { 'function foo()', '  ', 'end' },
    'da% deletes enclosing if..end'
  )

  -- di% deletes inside single-line parens
  bufnr = set_buf('', { 'call(hello world)' })
  api.nvim_win_set_cursor(0, { 1, 7 })
  feed('di%')
  assert_eq(api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'call()' }, 'di% deletes inside parens')
end)

test('Debounced extmark MatchParen highlighting', function()
  local bufnr = set_buf('lua', {
    'if a then',
    '  x()',
    'else',
    '  y()',
    'end',
  })
  api.nvim_win_set_cursor(0, { 1, 0 })
  highlight._refresh_now()
  local marks = api.nvim_buf_get_extmarks(bufnr, highlight._ns, 0, -1, { details = true })
  assert_eq(#marks, 3, 'highlights if, else, and end with 3 extmarks')
  assert_eq(marks[1][4].hl_group, 'MatchParen', 'uses MatchParen hl_group')

  -- Moving to non-delimiter clears extmarks.
  api.nvim_win_set_cursor(0, { 2, 2 })
  highlight._refresh_now()
  marks = api.nvim_buf_get_extmarks(bufnr, highlight._ns, 0, -1, {})
  assert_eq(#marks, 0, 'clears extmarks when not on delimiter')
end)

test('Performance on real normal.c (6,963 lines): CursorMoved + lookup latency', function()
  local normal_c = '/workspaces/fast-neovim/neovim/src/nvim/normal.c'
  if vim.fn.filereadable(normal_c) == 0 then
    return
  end
  vim.cmd('edit! ' .. normal_c)
  local bufnr = api.nvim_get_current_buf()
  pcall(vim.treesitter.start, bufnr)
  -- Warm up initial parse (same as when user has file open).
  local parser = vim.treesitter.get_parser(bufnr)
  if parser then
    parser:parse()
  end

  -- 1. Simulate 200 rapid CursorMoved events during scrolling (debounced!).
  local t0 = uv.hrtime()
  for lnum = 1500, 1699 do
    api.nvim_win_set_cursor(0, { lnum, 0 })
    api.nvim_exec_autocmds('CursorMoved', { modeline = false })
  end
  local scroll_ms = (uv.hrtime() - t0) / 1e6

  -- 2. Measure 100 direct engine.find_at() lookups across normal.c lines.
  local t1 = uv.hrtime()
  local hits = 0
  for lnum = 1500, 1599 do
    local res = engine.find_at(bufnr, lnum - 1, 2, { scan_line = false, max_lines = 500 })
    if res then
      hits = hits + 1
    end
  end
  local lookup_ms = (uv.hrtime() - t1) / 1e6

  io.write(string.format(
    '        [perf normal.c] 200x CursorMoved: %.2f ms (%.4f ms/step) | 100x find_at: %.2f ms (%.3f ms/lookup, %d hits)\n',
    scroll_ms,
    scroll_ms / 200,
    lookup_ms,
    lookup_ms / 100,
    hits
  ))
  assert_ok(scroll_ms / 200 < 0.2, 'CursorMoved per step must be < 0.2 ms')
  assert_ok(lookup_ms / 100 < 1.5, 'find_at average must be < 1.5 ms on 7k-line C file')
end)

test('Large C switch (120 cases) has no combinatorial query explosion', function()
  local lines = { 'void f(int x) {', '  switch (x) {' }
  for i = 1, 120 do
    lines[#lines + 1] = string.format('    case %d:', i)
    if i % 5 == 0 then
      lines[#lines + 1] = '      break;'
    end
  end
  lines[#lines + 1] = '    default:'
  lines[#lines + 1] = '      return;'
  lines[#lines + 1] = '  }'
  lines[#lines + 1] = '}'
  local bufnr = set_buf('c', lines)
  local t0 = uv.hrtime()
  local res = engine.find_at(bufnr, 2, 4, { scan_line = false, max_lines = 500 })
  local dt_ms = (uv.hrtime() - t0) / 1e6
  assert_ok(res ~= nil and res.key == 'switch', 'matches case inside large switch')
  assert_ok(dt_ms < 25, string.format('large switch lookup must be < 25ms (got %.2fms)', dt_ms))
end)

io.write(string.format('\nResults: %d passed, %d failed\n', passed, failed))
if failed > 0 then
  vim.cmd('cquit 1')
else
  vim.cmd('qall!')
end
