--- Fast, scope-local Treesitter delimiter engine with syntax-aware bracket fallback.
local api = vim.api
local ts = vim.treesitter

local M = {}

---@class matchup.Token
---@field kind 'open'|'mid'|'close'
---@field sr integer 0-indexed start row
---@field sc integer 0-indexed start col (byte)
---@field er integer 0-indexed end row (exclusive if ec==0? No: half-open [sr,sc)..(er,ec))
---@field ec integer 0-indexed end col (byte, exclusive)
---@field node TSNode?

---@class matchup.ScopeResult
---@field key string
---@field tokens matchup.Token[]
---@field idx integer 1-indexed index of the matched token (0 if from enclosing scope)
---@field sr integer scope start row
---@field sc integer scope start col
---@field er integer scope end row
---@field ec integer scope end col

-- Tiny single-entry cache for the most recent scope lookup.
---@type { bufnr: integer, tick: integer, lang: string, key: string, scope_id: string, tokens: matchup.Token[]? }
local last_cache = {
  bufnr = -1,
  tick = -1,
  lang = '',
  key = '',
  scope_id = '',
  tokens = nil,
}

---@param bufnr integer
---@param sr integer
---@param sc integer
---@param er integer
---@param ec integer
---@return integer, integer, integer, integer
local function clamp_range(bufnr, sr, sc, er, ec)
  -- Some grammars end a node at col 0 of the next line; pull back to end of prev line.
  if ec == 0 and er > sr then
    er = er - 1
    local line = api.nvim_buf_get_lines(bufnr, er, er + 1, false)[1] or ''
    ec = #line
  end
  if er == sr and ec < sc then
    ec = sc
  end
  return sr, sc, er, ec
end

---@param nodes TSNode[]
---@param bufnr integer
---@param meta vim.treesitter.query.TSMetadata?
---@return integer, integer, integer, integer, integer, integer
local function capture_range(nodes, bufnr, meta)
  local first = assert(nodes[1])
  local last = nodes[#nodes] or first
  local sr, sc, sb, er, ec, eb
  if meta and (meta.range or meta.offset) then
    local r = ts.get_range(first, bufnr, meta)
    sr, sc, sb, er, ec, eb = r[1], r[2], r[3], r[4], r[5], r[6]
    if last ~= first then
      local lr = ts.get_range(last, bufnr, meta)
      er, ec, eb = lr[4], lr[5], lr[6]
    end
  else
    sr, sc, sb = first:start()
    er, ec, eb = last:end_()
  end
  sr, sc, er, ec = clamp_range(bufnr, sr, sc, er, ec)
  return sr, sc, er, ec, sb, eb
end

---@param sr integer
---@param sc integer
---@param er integer
---@param ec integer
---@param row integer
---@param col integer
---@return boolean
local function pos_in_range(sr, sc, er, ec, row, col)
  if row < sr or row > er then
    return false
  end
  if row == sr and col < sc then
    return false
  end
  if row == er and col >= ec then
    return false
  end
  return true
end

-- Negative cache for languages whose matchup.scm fails to parse against the installed TS grammar.
local broken_queries = {} ---@type table<string, boolean>

---@param str string
---@param idx1 integer 1-indexed byte index
---@return boolean
local function is_escaped(str, idx1)
  local slashes = 0
  local p = idx1 - 1
  while p >= 1 and str:byte(p) == 92 do -- '\\'
    slashes = slashes + 1
    p = p - 1
  end
  return (slashes % 2) == 1
end

---@param bufnr integer
---@param row integer
---@param col integer
---@return vim.treesitter.LanguageTree?, vim.treesitter.Query?, string?
local function get_ts_query(bufnr, row, col)
  local ok, lang_tree = pcall(ts.get_parser, bufnr, nil, { error = false })
  if not ok or not lang_tree then
    return nil, nil, nil
  end

  -- Only ensure the single cursor row is parsed (fast, avoids full-file reparsing).
  pcall(lang_tree.parse, lang_tree, { row, row + 1 })

  ---@type vim.treesitter.LanguageTree?
  local nested = lang_tree:language_for_range({ row, col, row, col })
  while nested do
    local lang = nested:lang()
    if lang ~= 'comment' and not broken_queries[lang] then
      local qok, query = pcall(ts.query.get, lang, 'matchup')
      if not qok then
        broken_queries[lang] = true
      elseif query then
        return nested, query, lang
      end
    end
    nested = nested:parent()
  end
  return nil, nil, nil
end

--- Parse capture name like "open.if", "mid.if.1", "close.block", "scope.def", "skip".
---@param name string?
---@return string?, string?
local function parse_capture(name)
  if not name then
    return nil, nil
  end
  if name == 'skip' then
    return 'skip', ''
  end
  local kind, key = name:match('^([^.]+)%.([^.]+)')
  return kind, key
end

--- Collect direct tokens of a single @scope.<key> node.
---@param bufnr integer
---@param lang string
---@param query vim.treesitter.Query
---@param scope_node TSNode
---@param key string
---@param max_lines integer
---@return matchup.Token[]?
local function collect_scope_tokens(bufnr, lang, query, scope_node, key, max_lines)
  local scope_sr, _, scope_er, _ = scope_node:range()
  if max_lines > 0 and (scope_er - scope_sr) > max_lines then
    return nil
  end

  local tick = api.nvim_buf_get_changedtick(bufnr)
  local sid = scope_node:id()
  if last_cache.bufnr == bufnr
    and last_cache.tick == tick
    and last_cache.lang == lang
    and last_cache.key == key
    and last_cache.scope_id == sid
    and last_cache.tokens
  then
    return last_cache.tokens
  end

  -- First pass over ONLY `scope_node` (not root!): collect nested @scope.<key>, @skip, and candidates.
  ---@type table<string, boolean?>
  local scope_ids = { [sid] = true }
  ---@type table<string, boolean?>
  local skip_ids = {}
  local cands = {}

  for _, match, metadata in query:iter_matches(scope_node, bufnr, scope_sr, scope_er + 1, { match_limit = 256 }) do
    for id, nodes in pairs(match) do
      local kind, ckey = parse_capture(query.captures[id])
      if kind == 'skip' then
        for _, n in ipairs(nodes) do
          skip_ids[n:id()] = true
        end
      elseif ckey == key then
        if kind == 'scope' then
          for _, n in ipairs(nodes) do
            scope_ids[n:id()] = true
          end
        elseif kind == 'open' or kind == 'mid' or kind == 'close' then
          local sr, sc, er, ec = capture_range(nodes, bufnr, metadata[id])
          cands[#cands + 1] = {
            kind = kind,
            sr = sr,
            sc = sc,
            er = er,
            ec = ec,
            node = nodes[1],
          }
        end
      end
    end
  end

  -- Keep only candidates whose nearest enclosing @scope.<key> is `scope_node` (not a nested scope).
  local tokens = {}
  local seen = {}
  for _, c in ipairs(cands) do
    local cur = c.node
    local owner_sid = nil
    local skipped = false
    while cur do
      local cid = cur:id()
      if skip_ids[cid] then
        skipped = true
        break
      end
      if scope_ids[cid] then
        owner_sid = cid
        break
      end
      if cid == sid then
        owner_sid = sid
        break
      end
      cur = cur:parent()
    end

    if not skipped and owner_sid == sid then
      local dedup = string.format('%d:%d:%d:%d', c.sr, c.sc, c.er, c.ec)
      if not seen[dedup] then
        seen[dedup] = true
        tokens[#tokens + 1] = c
      end
    end
  end

  table.sort(tokens, function(a, b)
    if a.sr ~= b.sr then
      return a.sr < b.sr
    end
    return a.sc < b.sc
  end)

  last_cache.bufnr = bufnr
  last_cache.tick = tick
  last_cache.lang = lang
  last_cache.key = key
  last_cache.scope_id = sid
  last_cache.tokens = tokens

  return tokens
end

--- Find the tightest enclosing @scope.<key> for `node` from the single-row scope map.
---@param node TSNode
---@param scopes_by_key table<string, table<string, TSNode?>>
---@param key string
---@return TSNode?
local function find_enclosing_scope_node(node, scopes_by_key, key)
  local by_id = scopes_by_key[key]
  if not by_id then
    return nil
  end
  ---@type TSNode?
  local cur = node
  while cur do
    local snode = by_id[cur:id()]
    if snode then
      return snode
    end
    cur = cur:parent()
  end
  return nil
end

--- Parse `'matchpairs'` into open->close and close->open maps (single-byte ASCII pairs).
---@param bufnr integer
---@return table<string, string?>, table<string, string?>
local function get_bracket_pairs(bufnr)
  local mp = vim.bo[bufnr].matchpairs or '(:),{:},[:]'
  local open_to_close = {}
  local close_to_open = {}
  for o, c in mp:gmatch('([^:,]):([^:,])') do
    open_to_close[o] = c
    close_to_open[c] = o
  end
  return open_to_close, close_to_open
end

--- Fast bracket matching at exact (row, col): tries O(siblings) TS AST match first, then bounded Lua scan.
---@param bufnr integer
---@param row integer
---@param col integer
---@param max_lines integer
---@return matchup.ScopeResult?
local function match_bracket_at(bufnr, row, col, max_lines)
  local line = api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]
  if not line or col < 0 or col >= #line then
    return nil
  end
  local ch = line:sub(col + 1, col + 1)
  local open_to_close, close_to_open = get_bracket_pairs(bufnr)
  local want = open_to_close[ch]
  local is_open = want ~= nil
  if not is_open then
    want = close_to_open[ch]
  end
  if not want then
    return nil
  end

  -- Fast path 1: Treesitter sibling lookup (O(children) ~ 5us, 100% syntax-aware!).
  local ok_node, node = pcall(ts.get_node, {
    bufnr = bufnr,
    pos = { row, col },
    ignore_injections = false,
    include_anonymous = true,
  })
  if ok_node and node and not node:named() and node:type() == ch then
    local nsr, nsc, ner, nec = node:range()
    if nsr == row and nsc == col and ner == row and nec == col + 1 then
      local parent = node:parent()
      if parent then
        local siblings = {}
        ---@type integer?
        local my_i = nil
        for child in parent:iter_children() do
          siblings[#siblings + 1] = child
          if child:id() == node:id() then
            my_i = #siblings
          end
        end
        if my_i then
          local step = is_open and 1 or -1
          local depth = 1
          local i = my_i + step
          while i >= 1 and i <= #siblings do
            local s = siblings[i]
            if not s:named() then
              local st = s:type()
              if st == ch then
                depth = depth + 1
              elseif st == want then
                depth = depth - 1
                if depth == 0 then
                  local msr, msc, mer, mec = s:range()
                  ---@type matchup.Token
                  local t1 = { kind = is_open and 'open' or 'close', sr = row, sc = col, er = row, ec = col + 1, node = node }
                  ---@type matchup.Token
                  local t2 = { kind = is_open and 'close' or 'open', sr = msr, sc = msc, er = mer, ec = mec, node = s }
                  local open_t = is_open and t1 or t2
                  local close_t = is_open and t2 or t1
                  return {
                    key = 'bracket',
                    tokens = { open_t, close_t },
                    idx = is_open and 1 or 2,
                    sr = open_t.sr,
                    sc = open_t.sc,
                    er = close_t.er,
                    ec = close_t.ec,
                  }
                end
              end
            end
            i = i + step
          end
        end
      end
    end
  end

  -- Fast path 2: Bounded pure-Lua character scan (works in plain text, comments, strings, no-TS buffers).
  local total_lines = api.nvim_buf_line_count(bufnr)
  local limit = max_lines > 0 and max_lines or 2000
  local depth = 1
  local ch_b = ch:byte(1)
  local want_b = want:byte(1)

  if is_open then
    local last_row = math.min(total_lines - 1, row + limit)
    local lines = api.nvim_buf_get_lines(bufnr, row, last_row + 1, false)
    for li = 1, #lines do
      local s = lines[li]
      local start_c = (li == 1) and (col + 2) or 1
      for ci = start_c, #s do
        local b = s:byte(ci)
        if b == ch_b or b == want_b then
          if not is_escaped(s, ci) then
            if b == ch_b then
              depth = depth + 1
            else
              depth = depth - 1
              if depth == 0 then
                local mr = row + li - 1
                local mc = ci - 1
                local open_t = { kind = 'open', sr = row, sc = col, er = row, ec = col + 1 }
                local close_t = { kind = 'close', sr = mr, sc = mc, er = mr, ec = mc + 1 }
                return {
                  key = 'bracket',
                  tokens = { open_t, close_t },
                  idx = 1,
                  sr = row,
                  sc = col,
                  er = mr,
                  ec = mc + 1,
                }
              end
            end
          end
        end
      end
    end
  else
    local first_row = math.max(0, row - limit)
    local lines = api.nvim_buf_get_lines(bufnr, first_row, row + 1, false)
    for li = #lines, 1, -1 do
      local s = lines[li]
      local start_c = (li == #lines) and col or #s
      for ci = start_c, 1, -1 do
        local b = s:byte(ci)
        if b == ch_b or b == want_b then
          if not is_escaped(s, ci) then
            if b == ch_b then
              depth = depth + 1
            else
              depth = depth - 1
              if depth == 0 then
                local mr = first_row + li - 1
                local mc = ci - 1
                local open_t = { kind = 'open', sr = mr, sc = mc, er = mr, ec = mc + 1 }
                local close_t = { kind = 'close', sr = row, sc = col, er = row, ec = col + 1 }
                return {
                  key = 'bracket',
                  tokens = { open_t, close_t },
                  idx = 2,
                  sr = mr,
                  sc = mc,
                  er = row,
                  ec = col + 1,
                }
              end
            end
          end
        end
      end
    end
  end

  return nil
end

---@class matchup.FindOpts
---@field scan_line? boolean If true (for `%` motion), scan forward on cursor line if not directly on a delimiter
---@field quotes? boolean Match quote pairs from quote/matchup.scm (default false)
---@field max_lines? integer Max scope span in lines (default 500 for highlight, 2000 for motion)

--- Find the delimiter scope at (row, col) — O(1-line) TS query + scope-local match + bracket fallback.
---@param bufnr integer
---@param row integer 0-indexed
---@param col integer 0-indexed byte column
---@param opts? matchup.FindOpts
---@return matchup.ScopeResult?
function M.find_at(bufnr, row, col, opts)
  opts = opts or {}
  local max_lines = opts.max_lines or 1000
  local allow_quotes = opts.quotes == true

  -- 1. Try Treesitter matchup.scm on ONLY the single cursor row [row, row + 1).
  local nested, query, lang = get_ts_query(bufnr, row, col)
  if nested and query and lang then
    local tree = nested:tree_for_range({ row, col, row, col })
    local root = tree and tree:root()
    if root then
      ---@type table<string, table<string, TSNode?>>
      local scopes_by_key = {}
      local skip_ids = {}
      local on_cursor = {}
      local forward_on_line = {}

      for _, match, metadata in query:iter_matches(root, bufnr, row, row + 1, { match_limit = 256 }) do
        for id, nodes in pairs(match) do
          local kind, key = parse_capture(query.captures[id])
          if kind == 'skip' then
            for _, n in ipairs(nodes) do
              skip_ids[n:id()] = true
            end
          elseif kind == 'scope' and key then
            local bucket = scopes_by_key[key]
            if not bucket then
              bucket = {}
              scopes_by_key[key] = bucket
            end
            for _, n in ipairs(nodes) do
              bucket[n:id()] = n
            end
          elseif (kind == 'open' or kind == 'mid' or kind == 'close') and key then
            if allow_quotes or not key:find('quote', 1, true) then
              local sr, sc, er, ec, sb, eb = capture_range(nodes, bufnr, metadata[id])
              if pos_in_range(sr, sc, er, ec, row, col) then
                on_cursor[#on_cursor + 1] = {
                  kind = kind,
                  key = key,
                  sr = sr,
                  sc = sc,
                  er = er,
                  ec = ec,
                  len = eb - sb,
                  node = nodes[1],
                }
              elseif opts.scan_line and sr == row and sc > col then
                forward_on_line[#forward_on_line + 1] = {
                  kind = kind,
                  key = key,
                  sr = sr,
                  sc = sc,
                  er = er,
                  ec = ec,
                  len = eb - sb,
                  node = nodes[1],
                }
              end
            end
          end
        end
      end

      local function is_skipped(node)
        local cur = node
        while cur do
          if skip_ids[cur:id()] then
            return true
          end
          cur = cur:parent()
        end
        return false
      end

      local function resolve_candidate(cand)
        if is_skipped(cand.node) then
          return nil
        end
        local snode = find_enclosing_scope_node(cand.node, scopes_by_key, cand.key)
        if not snode then
          return nil
        end
        local tokens = collect_scope_tokens(bufnr, lang, query, snode, cand.key, max_lines)
        if not tokens or #tokens < 2 then
          return nil
        end
        local my_idx = nil
        for i, tok in ipairs(tokens) do
          if tok.sr == cand.sr and tok.sc == cand.sc then
            my_idx = i
            break
          end
        end
        if not my_idx then
          return nil
        end
        local ssr, ssc, ser, sec = snode:range()
        ssr, ssc, ser, sec = clamp_range(bufnr, ssr, ssc, ser, sec)
        return {
          key = cand.key,
          tokens = tokens,
          idx = my_idx,
          sr = ssr,
          sc = ssc,
          er = ser,
          ec = sec,
        }
      end

      -- Prefer smallest-span delimiter directly under cursor.
      if #on_cursor > 0 then
        table.sort(on_cursor, function(a, b)
          return a.len < b.len
        end)
        for _, cand in ipairs(on_cursor) do
          local res = resolve_candidate(cand)
          if res then
            return res
          end
        end
      end

      -- If cursor is directly on a bracket not covered by matchup.scm (e.g. `a[i]` or `(a+b)` in C),
      -- check bracket directly under cursor BEFORE scanning forward on the line!
      local direct_bracket = match_bracket_at(bufnr, row, col, max_lines)
      if direct_bracket then
        return direct_bracket
      end

      -- For `%` motion: if cursor wasn't on a delimiter, find earliest delimiter later on the same line
      -- (comparing both TS delimiters and plain brackets so whichever comes first wins!).
      if opts.scan_line then
        local line = api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ''
        local open_to_close, close_to_open = get_bracket_pairs(bufnr)
        ---@type integer?
        local best_bracket_col = nil
        for ci = col + 2, #line do
          local ch = line:sub(ci, ci)
          if open_to_close[ch] or close_to_open[ch] then
            best_bracket_col = ci - 1
            break
          end
        end

        table.sort(forward_on_line, function(a, b)
          if a.sc ~= b.sc then
            return a.sc < b.sc
          end
          return a.len < b.len
        end)

        for _, cand in ipairs(forward_on_line) do
          if best_bracket_col and best_bracket_col < cand.sc then
            local bres = match_bracket_at(bufnr, row, best_bracket_col, max_lines)
            if bres then
              return bres
            end
            best_bracket_col = nil
          end
          local res = resolve_candidate(cand)
          if res then
            return res
          end
        end

        if best_bracket_col then
          return match_bracket_at(bufnr, row, best_bracket_col, max_lines)
        end
      end

      return nil
    end
  end

  -- 2. Non-TS buffer fallback: direct bracket or forward scan on line.
  local direct = match_bracket_at(bufnr, row, col, max_lines)
  if direct then
    return direct
  end

  if opts.scan_line then
    local line = api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ''
    local open_to_close, close_to_open = get_bracket_pairs(bufnr)
    for ci = col + 2, #line do
      local ch = line:sub(ci, ci)
      if open_to_close[ch] or close_to_open[ch] then
        local res = match_bracket_at(bufnr, row, ci - 1, max_lines)
        if res then
          return res
        end
      end
    end
  end

  return nil
end

--- Find the `count`-th enclosing scope containing (row, col) for `[%`, `]%`, `i%`, `a%`.
---@param bufnr integer
---@param row integer 0-indexed
---@param col integer 0-indexed
---@param count? integer 1-indexed outward depth (default 1)
---@param opts? { strict?: boolean, quotes?: boolean, max_lines?: integer }
---@return matchup.ScopeResult?
function M.find_enclosing(bufnr, row, col, count, opts)
  opts = opts or {}
  count = math.max(1, count or 1)
  local max_lines = opts.max_lines or 2000
  local allow_quotes = opts.quotes == true
  local strict = opts.strict == true

  local nested, query, lang = get_ts_query(bufnr, row, col)
  if nested and query and lang then
    local tree = nested:tree_for_range({ row, col, row, col })
    local root = tree and tree:root()
    if root then
      local candidates = {}
      local seen_sid = {}

      for _, match in query:iter_matches(root, bufnr, row, row + 1, { match_limit = 256 }) do
        for id, nodes in pairs(match) do
          local kind, key = parse_capture(query.captures[id])
          if kind == 'scope' and key and (allow_quotes or not key:find('quote', 1, true)) then
            for _, n in ipairs(nodes) do
              local sid = n:id()
              local sk = sid .. ':' .. key
              if not seen_sid[sk] then
                seen_sid[sk] = true
                local sr, sc, sb = n:start()
                local er, ec, eb = n:end_()
                sr, sc, er, ec = clamp_range(bufnr, sr, sc, er, ec)
                if pos_in_range(sr, sc, er, ec, row, col) then
                  candidates[#candidates + 1] = {
                    node = n,
                    key = key,
                    sr = sr,
                    sc = sc,
                    er = er,
                    ec = ec,
                    len = eb - sb,
                  }
                end
              end
            end
          end
        end
      end

      -- Sort innermost -> outermost.
      table.sort(candidates, function(a, b)
        return a.len < b.len
      end)

      local found = 0
      for _, c in ipairs(candidates) do
        local tokens = collect_scope_tokens(bufnr, lang, query, c.node, c.key, max_lines)
        if tokens and #tokens >= 2 then
          local open_t = tokens[1]
          local close_t = tokens[#tokens]
          if pos_in_range(open_t.sr, open_t.sc, close_t.er, close_t.ec, row, col) then
            local on_boundary = pos_in_range(open_t.sr, open_t.sc, open_t.er, open_t.ec, row, col)
              or pos_in_range(close_t.sr, close_t.sc, close_t.er, close_t.ec, row, col)
            if not (strict and on_boundary) then
              found = found + 1
              if found == count then
                return {
                  key = c.key,
                  tokens = tokens,
                  idx = 0,
                  sr = c.sr,
                  sc = c.sc,
                  er = c.er,
                  ec = c.ec,
                }
              end
            end
          end
        end
      end
    end
  end

  -- Fallback: find enclosing bracket pair by scanning backwards for unmatched opener.
  local open_to_close, close_to_open = get_bracket_pairs(bufnr)
  local first_row = math.max(0, row - max_lines)
  local lines = api.nvim_buf_get_lines(bufnr, first_row, row + 1, false)
  local stack = {}
  local found = 0
  for li = #lines, 1, -1 do
    local s = lines[li]
    local r = first_row + li - 1
    local start_c = (li == #lines) and (strict and col or (col + 1)) or #s
    for ci = math.min(start_c, #s), 1, -1 do
      local ch = s:sub(ci, ci)
      if (close_to_open[ch] or open_to_close[ch]) and not is_escaped(s, ci) then
        if close_to_open[ch] then
          stack[#stack + 1] = close_to_open[ch]
        elseif open_to_close[ch] then
          if #stack > 0 and stack[#stack] == ch then
            stack[#stack] = nil
          elseif #stack == 0 then
            local res = match_bracket_at(bufnr, r, ci - 1, max_lines)
            if res then
              local close_t = res.tokens[#res.tokens]
              if pos_in_range(r, ci - 1, close_t.er, close_t.ec, row, col) then
                found = found + 1
                if found == count then
                  return res
                end
              end
            end
          end
        end
      end
    end
  end

  return nil
end

function M.clear_cache()
  last_cache.bufnr = -1
  last_cache.tokens = nil
  broken_queries = {}
end

return M
