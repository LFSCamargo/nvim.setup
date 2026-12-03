-- Simulated UI e2e: spawn a child Neovim over RPC and drive mouse, focus, and Escape.
-- Fake chat CLI binaries (from scripts/e2e.sh) record input under E2E_DIR.

for _, rel in ipairs({ '/.luarc.json', '/nvim/.luarc.json' }) do
  local luarc = vim.json.decode(table.concat(vim.fn.readfile(vim.env.SETUP_ROOT .. rel), '\n'))
  assert(vim.tbl_contains(luarc.diagnostics.globals, 'vim'), rel .. ' must declare vim as a global')
end
assert(
  not table.concat(vim.fn.readfile(vim.env.SETUP_ROOT .. '/nvim/init.lua'), '\n'):find('ttymouse', 1, true),
  'ttymouse was removed; setting it crashes Neovim 0.12+'
)

local exit_status
local suite_start = vim.uv.hrtime()
local block_start = suite_start
local max_block_sec = tonumber(vim.env.E2E_BLOCK_TIMEOUT_SEC) or 60
local max_suite_sec = tonumber(vim.env.E2E_TIMEOUT_SEC) or 60
local raw_print = print
print = function(...)
  local first = tostring(select(1, ...) or '')
  if first:find('^PASS:') then
    local now = vim.uv.hrtime()
    local block_sec = (now - block_start) / 1e9
    local total_sec = (now - suite_start) / 1e9
    block_start = now
    assert(
      block_sec <= max_block_sec,
      string.format('%s exceeded %ds threshold (took %.2fs)', first, max_block_sec, block_sec)
    )
    assert(
      total_sec <= max_suite_sec,
      string.format('E2E suite exceeded %ds threshold at %s (took %.2fs)', max_suite_sec, first, total_sec)
    )
  end
  raw_print(...)
  io.stdout:flush()
end

local watchdog = vim.uv.new_timer()
watchdog:start(max_suite_sec * 1000, 0, function()
  io.stderr:write(string.format('ERROR: E2E suite hung and exceeded %ds threshold\n', max_suite_sec))
  os.exit(124)
end)

local child = vim.fn.jobstart({
  vim.v.progpath,
  '--embed',
  '-n',
  '--cmd',
  'set runtimepath^=' .. vim.fn.fnameescape(vim.env.SETUP_ROOT .. '/nvim'),
  '-u',
  'NONE',
  '-c',
  'luafile ' .. vim.fn.fnameescape(vim.env.SETUP_ROOT .. '/scripts/e2e/e2e-init.lua'),
}, {
  rpc = true,
  on_exit = function(_, status)
    exit_status = status
  end,
})
assert(child > 0, 'Could not start Neovim')

local function request(method, ...)
  local result = vim.rpcrequest(child, method, ...)
  if result == vim.NIL then
    return nil
  end
  -- Terminal-normal accepts normal keys; Neovim 0.12 reports it as nt.
  if method == 'nvim_get_mode' and result.mode == 'nt' then
    result.mode = 'n'
  end
  return result
end

local function eval(code)
  return request('nvim_exec_lua', code, {})
end

local function wait_for(description, predicate)
  vim.wait(20) -- Let queued UI input run before inspecting its result.
  assert(vim.wait(5000, predicate, 20), 'Timed out waiting for ' .. description)
end

local ok, err = xpcall(function()
  request('nvim_ui_attach', 120, 40, { rgb = true })
  assert(
    eval([[
      local tree = require('nvim-tree.api').tree
      local reload = tree.reload
      local calls = 0
      tree.reload = function() calls = calls + 1 end
      require('modules.icons').apply()
      tree.reload = reload
      return calls == 0
    ]]),
    'applying icons before the Files tree opens must not reload an unconfigured nvim-tree'
  )
  assert(eval('return vim.o.more == false'), 'e2e-init must disable more so notify cannot hit-enter')
  assert(
    eval('return vim.o.mousemoveevent and not vim.o.wrap and vim.o.sidescroll == 1 and vim.o.sidescrolloff == 0'),
    'horizontal scrolling must configure its options on startup'
  )
  assert(
    eval([[
    local parsed
    require('modules.sidebar.status').parse('## main\0 M changed.txt\0R  new.txt\0old.txt\0?? added.txt\0',
      function() return true end,
      function(branch, groups) parsed = { branch = branch, groups = groups } end)
    assert(parsed and parsed.branch == 'main')
    local ahead
    require('modules.sidebar.status').parse('## main...origin/main [ahead 2]\0 M changed.txt\0',
      function() return true end,
      function(branch) ahead = branch end)
    assert(ahead == 'main', 'ahead header must use the local branch, got ' .. tostring(ahead))
    assert(parsed.groups.staged[1].path == 'new.txt' and parsed.groups.staged[1].old == 'old.txt')
    assert(parsed.groups.unstaged[1].path == 'changed.txt' and parsed.groups.unstaged[2].path == 'added.txt')
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].modifiable = false
    assert(require('modules.shared.buffer').replace(buf, { 'updated' }))
    assert(vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1] == 'updated' and not vim.bo[buf].modifiable)
    vim.api.nvim_buf_delete(buf, { force = true })
    return true
  ]]),
    'module parser and shared read-only buffer helper failed'
  )
  assert(
    eval([[
    local plugins = require('modules.plugins')
    local first, second = plugins.specs(), plugins.specs()
    local found
    for _, spec in ipairs(first) do
      if spec[1] == 'mihovilrak/scroll.nvim' then
        found = spec
      end
    end
    return #first == #second
      and first[1][1] == 'ellisonleao/gruvbox.nvim'
      and found == nil
  ]]),
    'plugin module must return stable specs without scroll.nvim'
  )
  local visual = eval("return vim.api.nvim_get_hl(0, { name = 'Visual', link = false })")
  local normal = eval("return vim.api.nvim_get_hl(0, { name = 'Normal', link = false })")
  assert(visual.bg or visual.ctermbg or visual.reverse, 'Visual selection needs a background')
  assert(not normal.bg and not normal.ctermbg and not normal.reverse, 'Normal must stay transparent')
  assert(
    eval([[
      local a = require('modules.appearance')
      assert(a.default_ansi()[1] == '#cd0000' and a.default_ansi()[15] == '#ffffff')
      local ansi = a.theme_ansi()
      local stock = a.default_ansi()
      assert(ansi[0] == stock[0] and ansi[7] == stock[7] and ansi[15] == stock[15])
      assert(ansi[11] == a.tab_accent)
      assert(a.apply_terminal_colors() == true)
      assert(vim.g.terminal_color_0 == '#000000' and vim.g.terminal_color_7 == '#e5e5e5')
      vim.env.TERM_PROGRAM = 'WarpTerminal'
      vim.env.WARP_IS_LOCAL_SHELL_SESSION = '1'
      local env = require('modules.agents').term_env()
      return env.TERM == 'xterm-256color'
        and env.TERM_PROGRAM == 'xterm'
        and env.COLORTERM == '256color'
        and env.FORCE_COLOR == '2'
        and env.TERM_THEME == 'dark'
        and env.COLORFGBG == '15;0'
        and env.NO_COLOR == nil
        and env.WARP_IS_LOCAL_SHELL_SESSION == nil
        and not a.keeps_fill('Terminal')
        and not a.keeps_fill('TerminalNormal')
    ]]),
    'every agent job must get an xterm-256 TTY so Cursor prompt spaces stay intact'
  )
  wait_for('startup and chat sessions', function()
    return eval("local a = require('modules.agents'); return vim.tbl_count(a.sessions) == 2 and a.win ~= nil")
  end)
  local chat = eval("return require('modules.agents').win")
  local editor = request('nvim_get_current_win')
  assert(editor ~= chat, 'Startup should focus the editor')
  assert(
    eval([[
    local home = require('modules.home')
    local tabs = require('modules.tabs')
    assert(home.is_home(vim.api.nvim_get_current_buf()))
    assert(not tabs.editor_buf(vim.api.nvim_get_current_buf()))
    return true
  ]]),
    'empty startup must show Home without an editor tab'
  )
  request('nvim_input', 'jjj<CR>')
  wait_for('home New File action', function()
    return eval("return require('modules.tabs').editor_buf(vim.api.nvim_get_current_buf())")
  end)
  request('nvim_input', '<C-w>')
  wait_for('Home after closing final tab', function()
    return eval("return require('modules.home').is_home(vim.api.nvim_get_current_buf())")
  end)
  request('nvim_input', 'n')
  wait_for('new editor after Home', function()
    return eval("return require('modules.tabs').editor_buf(vim.api.nvim_get_current_buf())")
  end)
  assert(
    eval([[
    return dofile(vim.env.SETUP_ROOT .. '/scripts/tests/home-breadcrumb.lua')()
  ]]),
    'breadcrumb must show a compact yellow path with folder separators and a solid cap, and exclude Home'
  )
  print('PASS: Home startup, New File, last-tab close, and file breadcrumb')
  local chat_term = eval([[
      local win = require('modules.agents').win
      vim.api.nvim_exec_autocmds('BufWinEnter', { buffer = vim.api.nvim_win_get_buf(win) })
      local flushed = false
      vim.schedule(function()
        flushed = true
      end)
      vim.wait(500, function()
        return flushed
      end)
      local appearance = require('modules.appearance')
      local fg = tonumber(appearance.fg:sub(2), 16)
      local term = vim.api.nvim_get_hl(0, { name = 'Terminal', link = false })
      local term_normal = vim.api.nvim_get_hl(0, { name = 'TerminalNormal', link = false })
      -- An opaque Terminal fill made the chat pane a slab; wrap broke the
      -- Cursor Agent input box. Gutters still steal TTY cells.
      return {
        term_bg = term.bg,
        term_fg = term.fg,
        want_fg = fg,
        term_normal_bg = term_normal.bg,
        wrap = vim.wo[win].wrap,
        fillchars = vim.wo[win].fillchars,
        winhighlight = vim.wo[win].winhighlight,
        signcolumn = vim.wo[win].signcolumn,
        number = vim.wo[win].number,
        relativenumber = vim.wo[win].relativenumber,
        foldcolumn = vim.wo[win].foldcolumn,
      }
    ]])
  assert(
    not chat_term.term_bg
      and chat_term.term_fg == chat_term.want_fg
      and not chat_term.term_normal_bg
      and chat_term.wrap == false
      and (chat_term.fillchars or ''):find('eob: ', 1, true)
      and chat_term.winhighlight == ''
      and chat_term.signcolumn == 'no'
      and chat_term.number == false
      and chat_term.relativenumber == false
      and chat_term.foldcolumn == '0',
    'chat pane must stay transparent and nowrap: ' .. vim.inspect(chat_term)
  )
  assert(
    eval([[
    local want = math.max(1, math.floor(vim.o.columns * 0.28))
    return vim.api.nvim_win_get_width(require('modules.agents').win) == want
  ]]),
    'chat pane should be 28% of the editor width'
  )

  local function statusline()
    return eval([[
      vim.cmd('redrawstatus')
      return vim.api.nvim_eval_statusline(vim.o.statusline, { highlights = true }).str
    ]])
  end
  assert(eval('return vim.o.laststatus') == 3, 'statusline should be one global bar')
  assert(eval('return vim.o.showmode') == false, 'mode text should live in the statusline')
  local mode_hl = eval("return vim.api.nvim_get_hl(0, { name = 'SLModeNormal', link = false })")
  local insert_hl = eval("return vim.api.nvim_get_hl(0, { name = 'SLModeInsert', link = false })")
  local bar_hl = eval("return vim.api.nvim_get_hl(0, { name = 'StatusLine', link = false })")
  local function hl_hex(hl)
    local bg = hl.bg or hl.ctermbg
    assert(bg, 'mode highlight needs a fill')
    return string.format('#%06x', bg)
  end
  assert(hl_hex(mode_hl) == '#d79921', 'NORMAL should be faded Gruvbox yellow, got ' .. hl_hex(mode_hl))
  assert(hl_hex(insert_hl) == '#cc241d', 'INSERT should be faded Gruvbox red, got ' .. hl_hex(insert_hl))
  local terminal_hl = eval("return vim.api.nvim_get_hl(0, { name = 'SLModeTerminal', link = false })")
  assert(hl_hex(terminal_hl) == '#d79921', 'TERMINAL should use the yellow accent')
  local right_hl = eval("return vim.api.nvim_get_hl(0, { name = 'SLRight', link = false })")
  local right_sep_hl = eval("return vim.api.nvim_get_hl(0, { name = 'SLRightSep', link = false })")
  assert(right_hl.bg == right_sep_hl.fg, 'right powerline point must meet its segment without a seam')
  assert(right_sep_hl.bg == bar_hl.bg, 'right powerline point must blend into the statusline')
  assert(hl_hex(right_hl) == '#fabd2f', 'cursor segment should use the active-tab accent, got ' .. hl_hex(right_hl))
  local tab_hl = eval("return vim.api.nvim_get_hl(0, { name = 'PaneTabActive', link = false })")
  local tab_fg = tab_hl.fg or tab_hl.ctermfg
  assert(tab_fg, 'active tab needs a foreground')
  assert(
    string.format('#%06x', tab_fg) == '#1d2021' and hl_hex(tab_hl) == '#fabd2f',
    'active tab should use black text on a bright yellow fill'
  )
  assert(bar_hl.bg or bar_hl.ctermbg, 'statusline bar needs a fill')
  local stl = statusline()
  assert(stl:find('NORMAL', 1, true), 'statusline should show NORMAL, got: ' .. stl)
  assert(stl:find('NORMAL ', 1, true), 'mode segment should point right like an editor tab: ' .. stl)
  local raise_at = stl:find('', 1, true)
  assert(raise_at, 'cursor segment should point left like an agent tab: ' .. stl)
  assert(not stl:find('', raise_at, true), 'cursor segment should sit flush on the right: ' .. stl)
  assert(
    not stl:find('', 1, true) and not stl:find('', 1, true),
    'statusline should not stack thin chevrons: ' .. stl
  )
  assert(not stl:find('utf%-8'), 'default utf-8 should stay off the statusline: ' .. stl)
  request('nvim_input', 'i')
  wait_for('insert mode for statusline', function()
    return request('nvim_get_mode').mode == 'i'
  end)
  stl = statusline()
  assert(stl:find('INSERT', 1, true), 'statusline should show INSERT, got: ' .. stl)
  request('nvim_input', '<Esc>')
  wait_for('normal mode after statusline insert', function()
    local mode = request('nvim_get_mode').mode
    return mode ~= 'i' and mode ~= 't'
  end)
  local rich = eval([[
    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_win_get_buf(win)
    local saved = {
      modified = vim.bo[buf].modified,
      fenc = vim.bo[buf].fileencoding,
      ff = vim.bo[buf].fileformat,
      et = vim.bo[buf].expandtab,
      ts = vim.bo[buf].tabstop,
      sw = vim.bo[buf].shiftwidth,
      ft = vim.bo[buf].filetype,
      head = vim.b[buf].gitsigns_head,
      dict = vim.b[buf].gitsigns_status_dict,
    }
    vim.bo[buf].filetype = 'lua'
    vim.bo[buf].modified = true
    vim.bo[buf].fileencoding = 'latin1'
    vim.bo[buf].fileformat = 'dos'
    vim.bo[buf].expandtab = false
    vim.bo[buf].tabstop = 4
    vim.bo[buf].shiftwidth = 4
    vim.b[buf].gitsigns_head = 'feature'
    vim.b[buf].gitsigns_status_dict = { head = 'feature', added = 3, changed = 1, removed = 2 }
    local ns = vim.api.nvim_create_namespace('e2e-stl')
    vim.diagnostic.set(ns, buf, {
      {
        lnum = 0,
        col = 0,
        severity = vim.diagnostic.severity.ERROR,
        message = 'boom',
        source = 'typescript',
      },
      {
        lnum = 0,
        col = 1,
        severity = vim.diagnostic.severity.WARN,
        message = 'careful',
        source = 'eslint',
      },
    })
    vim.cmd('redrawstatus')
    local text = vim.api.nvim_eval_statusline(vim.o.statusline, { highlights = true, winid = win }).str
    vim.diagnostic.reset(ns, buf)
    vim.bo[buf].modified = saved.modified
    vim.bo[buf].fileencoding = saved.fenc
    vim.bo[buf].fileformat = saved.ff
    vim.bo[buf].expandtab = saved.et
    vim.bo[buf].tabstop = saved.ts
    vim.bo[buf].shiftwidth = saved.sw
    vim.bo[buf].filetype = saved.ft
    vim.b[buf].gitsigns_head = saved.head
    vim.b[buf].gitsigns_status_dict = saved.dict
    return text
  ]])
  for _, needle in ipairs({
    'feature',
    '+3',
    '~1',
    '-2',
    'TS E:1',
    'ESLint W:1',
    'latin1',
    'CRLF',
    'tabs:4',
    'lua',
    '●',
    '[New]',
  }) do
    assert(rich:find(needle, 1, true), 'statusline missing ' .. needle .. ': ' .. rich)
  end
  local rich_raise = rich:find('', 1, true)
  assert(
    rich:find('', 1, true) and rich_raise and rich:find('', 1, true) < rich_raise,
    'rich statusline points should face inward: ' .. rich
  )
  assert(not rich:find('', rich_raise, true), 'rich cursor segment should sit flush on the right: ' .. rich)
  assert(
    not rich:find('', 1, true) and not rich:find('', 1, true),
    'rich statusline should not stack thin chevrons: ' .. rich
  )
  local pct = eval([[
    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, vim.env.E2E_DIR .. '/100%.lua')
    local prev = vim.api.nvim_win_get_buf(win)
    vim.api.nvim_win_set_buf(win, buf)
    vim.cmd('redrawstatus')
    local text = vim.api.nvim_eval_statusline(vim.o.statusline, { highlights = true, winid = win }).str
    vim.api.nvim_win_set_buf(win, prev)
    vim.api.nvim_buf_delete(buf, { force = true })
    return text
  ]])
  assert(pct:find('100%.lua', 1, true), 'statusline should escape % in filenames: ' .. pct)
  local files = eval([[
    local win = vim.api.nvim_get_current_win()
    local prev = vim.api.nvim_win_get_buf(win)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].filetype = 'NvimTree'
    vim.api.nvim_win_set_buf(win, buf)
    vim.cmd('redrawstatus')
    local text = vim.api.nvim_eval_statusline(vim.o.statusline, { highlights = true, winid = win }).str
    vim.api.nvim_win_set_buf(win, prev)
    vim.api.nvim_buf_delete(buf, { force = true })
    return text
  ]])
  assert(files:find('Files', 1, true), 'statusline should name the Files tree: ' .. files)
  local chat_stl = eval([[
    local win = require('modules.agents').win
    local prev = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(win)
    vim.cmd.stopinsert()
    vim.cmd('redrawstatus')
    local text = vim.api.nvim_eval_statusline(vim.o.statusline, { highlights = true, winid = win }).str
    vim.api.nvim_set_current_win(prev)
    vim.cmd.stopinsert()
    return text
  ]])
  assert(
    chat_stl:find('Codex', 1, true) or chat_stl:find('Agent', 1, true),
    'statusline should name the chat session: ' .. chat_stl
  )
  local codex_glyph = eval("return require('modules.icons').agent_glyph('codex')")
  local cursor_glyph = eval("return require('modules.icons').agent_glyph('cursor')")
  assert(
    chat_stl:find(codex_glyph, 1, true) or chat_stl:find(cursor_glyph, 1, true),
    'statusline should show the active AI agent brand glyph: ' .. chat_stl
  )
  local chat_usage = eval([[
    local agents = require('modules.agents')
    local win = agents.win
    local prev = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(win)
    vim.cmd.stopinsert()
    local buf = vim.api.nvim_win_get_buf(win)
    local id = vim.b[buf].chat_id
    local name = id and agents.sessions[id] and agents.sessions[id].name or 'codex'
    vim.g.statusline_agent_usage = { [name] = '62% 5h' }
    vim.cmd('redrawstatus')
    local text = vim.api.nvim_eval_statusline(vim.o.statusline, { highlights = true, winid = win }).str
    vim.g.statusline_agent_usage = nil
    vim.api.nvim_set_current_win(prev)
    vim.cmd.stopinsert()
    return text .. '|' .. name
  ]])
  local usage_name = chat_usage:match('|(%w+)$') or ''
  local usage_stl = chat_usage:gsub('|%w+$', '')
  assert(usage_name ~= '', 'expected a chat agent name for usage: ' .. chat_usage)
  local usage_title = ({
    codex = 'Codex Usage',
    cursor = 'Cursor Usage',
    claude = 'Claude Usage',
    opencode = 'OpenCode Usage',
    antigravity = 'Antigravity Usage',
  })[usage_name] or (usage_name .. ' Usage')
  assert(usage_stl:find(usage_title, 1, true), 'focused chat should name usage: ' .. usage_stl)
  assert(
    usage_stl:find('62', 1, true) and usage_stl:find('5h', 1, true),
    'focused chat should show usage detail: ' .. usage_stl
  )
  local search = eval([[
    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_win_get_buf(win)
    local prev_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'foo', 'foo', 'bar' })
    vim.fn.setreg('/', 'foo')
    vim.opt.hlsearch = true
    vim.fn.search('foo', 'c')
    vim.fn.searchcount({ recompute = true })
    vim.cmd('redrawstatus')
    local text = vim.api.nvim_eval_statusline(vim.o.statusline, { highlights = true, winid = win }).str
    vim.opt.hlsearch = false
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, prev_lines)
    vim.bo[buf].modified = false
    return text
  ]])
  assert(search:find('1/2', 1, true), 'statusline should show search matches: ' .. search)
  print('PASS: colorful statusline with mode, git, diagnostics, and file info')

  local formatters = eval('return require("modules.format").formatters_by_ft')
  assert(
    formatters.lua[1] == 'stylua',
    'Lua should format with StyLua, got: ' .. tostring(formatters.lua and formatters.lua[1])
  )
  assert(formatters.html[1] == 'prettierd', 'HTML should format with prettierd')
  assert(formatters.markdown[1] == 'prettierd', 'Markdown should format with prettierd')
  assert(formatters.sh[1] == 'shfmt', 'shell should format with shfmt')
  print('PASS: Space f formatters cover Lua, web, markdown, and shell')

  local comment = eval([[
    local win = vim.api.nvim_get_current_win()
    local prev = vim.api.nvim_win_get_buf(win)
    local buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(buf, vim.env.E2E_DIR .. '/comment.lua')
    vim.bo[buf].filetype = 'lua'
    vim.bo[buf].commentstring = '-- %s'
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'hello world', 'second line' })
    vim.api.nvim_win_set_buf(win, buf)
    vim.cmd.stopinsert()
    local normal = vim.fn.maparg('<C-/>', 'n', false, true)
    local visual = vim.fn.maparg('<C-/>', 'x', false, true)
    local insert = vim.fn.maparg('<C-/>', 'i', false, true)
    local function feed(keys)
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'mx', false)
    end
    vim.api.nvim_win_set_cursor(win, { 1, 0 })
    feed('<C-/>')
    local line1 = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    feed('<C-/>')
    local line1_back = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    vim.api.nvim_win_set_cursor(win, { 1, 0 })
    feed('Vj<C-/>')
    local visual_lines = vim.api.nvim_buf_get_lines(buf, 0, 2, false)
    vim.api.nvim_win_set_cursor(win, { 1, 0 })
    feed('Vj<C-_>')
    local visual_back = vim.api.nvim_buf_get_lines(buf, 0, 2, false)
    vim.api.nvim_win_set_cursor(win, { 1, 0 })
    feed('i<C-/>')
    local insert_line = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    vim.api.nvim_win_set_cursor(win, { 1, 0 })
    feed('i<C-_>')
    local insert_back = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    return {
      normal = normal.rhs,
      normal_noremap = normal.noremap,
      visual = visual.rhs,
      visual_noremap = visual.noremap,
      insert = insert.rhs,
      insert_noremap = insert.noremap,
      line1 = line1,
      line1_back = line1_back,
      visual_lines = visual_lines,
      visual_back = visual_back,
      insert_line = insert_line,
      insert_back = insert_back,
      prev = prev,
      buf = buf,
      win = win,
    }
  ]])
  assert(
    comment.normal == 'gcc' and comment.normal_noremap == 0,
    'Ctrl+/ normal mapping should remap to gcc, got: ' .. vim.inspect(comment)
  )
  assert(
    comment.visual == 'gc' and comment.visual_noremap == 0,
    'Ctrl+/ visual mapping should remap to gc, got: ' .. vim.inspect(comment)
  )
  assert(
    comment.insert == '<C-o>gcc' and comment.insert_noremap == 0,
    'Ctrl+/ insert mapping should remap to <C-o>gcc, got: ' .. vim.inspect(comment)
  )
  assert(
    comment.line1 == '-- hello world',
    'Ctrl+/ in normal mode should comment the line, got: ' .. tostring(comment.line1)
  )
  assert(
    comment.line1_back == 'hello world',
    'Ctrl+/ in normal mode should uncomment the line, got: ' .. tostring(comment.line1_back)
  )
  assert(
    comment.visual_lines[1] == '-- hello world' and comment.visual_lines[2] == '-- second line',
    'Ctrl+/ in visual mode should comment the selection, got: ' .. vim.inspect(comment.visual_lines)
  )
  assert(
    comment.visual_back[1] == 'hello world' and comment.visual_back[2] == 'second line',
    'Ctrl+_ in visual mode should uncomment the selection, got: ' .. vim.inspect(comment.visual_back)
  )
  assert(
    comment.insert_line == '-- hello world',
    'Ctrl+/ in insert mode should comment the line, got: ' .. tostring(comment.insert_line)
  )
  assert(
    comment.insert_back == 'hello world',
    'Ctrl+_ in insert mode should uncomment the line, got: ' .. tostring(comment.insert_back)
  )
  eval(string.format(
    [[
    local win, buf, prev = %d, %d, %d
    if vim.api.nvim_win_is_valid(win) and vim.api.nvim_buf_is_valid(prev) then
      vim.api.nvim_win_set_buf(win, prev)
    end
    if vim.api.nvim_buf_is_valid(buf) then
      vim.bo[buf].modified = false
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  ]],
    comment.win,
    comment.buf,
    comment.prev
  ))
  print('PASS: Ctrl+/ maps to built-in comment toggle')

  local sidebar_hide = eval([[
    local sidebar = require('modules.sidebar')
    local agents = require('modules.agents')
    local files_bar = sidebar.winbar()
    local chat_win = agents.win
    local here = vim.api.nvim_get_current_win()
    if chat_win and vim.api.nvim_win_is_valid(chat_win) then
      vim.api.nvim_set_current_win(chat_win)
    end
    local chat_raw = require('modules.tabs').render()
    vim.api.nvim_set_current_win(here)
    vim.cmd('SidebarHideLeft')
    local left_hidden = sidebar.view == 'hidden'
    vim.cmd('SidebarHideLeft')
    local left_restored = sidebar.view == 'files'
    return {
      files_bar_has_hide = not not files_bar:find('SidebarHideBothClick', 1, true),
      chat_bar_has_hide = not not chat_raw:find('ChatPaneHideClick', 1, true),
      left_hidden = left_hidden,
      left_restored = left_restored,
    }
  ]])
  assert(sidebar_hide.files_bar_has_hide, 'left sidebar winbar should have a hide-both button')
  assert(sidebar_hide.chat_bar_has_hide, 'right sidebar winbar should have a hide-both button')
  assert(sidebar_hide.left_hidden, 'SidebarHideLeft should hide the left sidebar')
  assert(sidebar_hide.left_restored, 'SidebarHideLeft again should restore the left sidebar')
  print('PASS: left sidebar hide key and winbar button')

  local tabs = eval([[
    local win = vim.api.nvim_get_current_win()
    local prev = vim.api.nvim_win_get_buf(win)
    local a = vim.api.nvim_create_buf(true, false)
    local b = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(a, vim.env.E2E_DIR .. '/one.lua')
    vim.api.nvim_buf_set_name(b, vim.env.E2E_DIR .. '/two.lua')
    vim.bo[a].modified = false
    vim.bo[b].modified = false
    vim.api.nvim_set_hl(0, 'DevIconTest', { fg = 0x83a598 })
    vim.api.nvim_win_set_buf(win, a)
    vim.cmd('redrawstatus')
    local bar = vim.api.nvim_eval_statusline(
      vim.api.nvim_get_option_value('winbar', { win = win }),
      { use_winbar = true, winid = win }
    ).str
    local sidebar = require('modules.sidebar')
    local files = vim.api.nvim_eval_statusline(sidebar.winbar(), { use_winbar = true }).str
    local icons = require('modules.icons').sidebar
    sidebar.view = 'git'
    local git_raw = sidebar.winbar()
    local git_bar = vim.api.nvim_eval_statusline(sidebar.winbar(), { use_winbar = true }).str
    sidebar.view = 'settings'
    local settings_bar = vim.api.nvim_eval_statusline(sidebar.winbar(), { use_winbar = true }).str
    sidebar.view = 'themes'
    local themes_bar = vim.api.nvim_eval_statusline(sidebar.winbar(), { use_winbar = true }).str
    sidebar.view = 'extensions'
    local extensions_bar = vim.api.nvim_eval_statusline(sidebar.winbar(), { use_winbar = true }).str
    sidebar.view = 'files'
    local function has(bar, ...)
      for _, needle in ipairs({ ... }) do
        if not bar:find(needle, 1, true) then
          return false
        end
      end
      return true
    end
    local function lacks(bar, ...)
      for _, needle in ipairs({ ... }) do
        if bar:find(needle, 1, true) then
          return false
        end
      end
      return true
    end
    local function count(bar, needle)
      local n, from = 0, 1
      while true do
        local i = bar:find(needle, from, true)
        if not i then
          return n
        end
        n = n + 1
        from = i + #needle
      end
    end
    local thin = ''
    local icon_bar = has(files, icons.files, icons.git, icons.settings, icons.themes, icons.extensions, 'Files', '', thin)
      and lacks(files, 'Git', 'Settings', 'Themes', 'Extensions', '>')
      and count(files, '') == 1
      and count(files, thin) == 3
      and has(git_bar, icons.files, icons.git, 'Git', '', thin)
      and lacks(git_bar, 'Files', 'Settings', 'Themes', 'Extensions', '>')
      and count(git_bar, '') == 1
      and count(git_bar, thin) == 2
      and has(settings_bar, icons.files, icons.git, icons.settings, 'Settings', '', thin)
      and lacks(settings_bar, 'Files', 'Git', 'Themes', 'Extensions', '>')
      and count(settings_bar, '') == 1
      and count(settings_bar, thin) == 2
      and has(themes_bar, icons.files, icons.git, icons.settings, icons.themes, 'Themes', '', thin)
      and lacks(themes_bar, 'Files', 'Git', 'Settings', 'Extensions', '>')
      and count(themes_bar, '') == 1
      and count(themes_bar, thin) == 2
      and has(extensions_bar, icons.files, icons.git, icons.settings, icons.themes, icons.extensions, 'Extensions', '', thin)
      and lacks(extensions_bar, 'Files', 'Git', 'Settings', 'Themes', '>')
      and count(extensions_bar, '') == 1
      and count(extensions_bar, thin) == 3
    local chat = require('modules.agents').win
    local chat_bar = vim.api.nvim_eval_statusline(
      vim.api.nvim_get_option_value('winbar', { win = chat }),
      { use_winbar = true, winid = chat }
    ).str
    local vert = vim.opt.fillchars:get().vert
    if type(vert) ~= 'string' or vert == '' then vert = '│' end
    local function hex(hl, key)
      local n = hl[key]
      return n and string.format('#%06x', n) or nil
    end
    local wb = vim.api.nvim_get_hl(0, { name = 'WinBar', link = false })
    local sep = vim.api.nvim_get_hl(0, { name = 'PaneTabSep', link = false })
    local active = vim.api.nvim_get_hl(0, { name = 'PaneTabActive', link = false })
    local inactive = vim.api.nvim_get_hl(0, { name = 'PaneTabInactive', link = false })
    local icon_hl = vim.api.nvim_get_hl(0, { name = 'PaneTabIconDevIconTest', link = false })
    local needle = 'two.lua ×'
    local i = bar:find(needle, 1, true)
    local close_col = i and vim.fn.strdisplaywidth(bar:sub(1, i + #'two.lua ' - 1)) or -1
    local raw = require('modules.tabs').render()
    local here = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(chat)
    local chat_raw = require('modules.tabs').render()
    local agents = require('modules.agents')
    local fake_id = 1
    for id in pairs(agents.sessions) do
      fake_id = math.max(fake_id, id + 1)
    end
    local fake_buf = vim.api.nvim_create_buf(false, true)
    agents.sessions[fake_id] = { buf = fake_buf, name = 'cursor', label = 'Agent 2', exited = false }
    local chat_width = vim.api.nvim_win_get_width(chat)
    vim.api.nvim_win_set_width(chat, 60)
    local two_chat_raw = require('modules.tabs').render()
    local two_chat_bar = vim.api.nvim_eval_statusline(two_chat_raw, { use_winbar = true, winid = chat }).str
    local chat_icon_hl = vim.api.nvim_get_hl(0, { name = 'PaneTabIconAgentIconCursor', link = false })
    vim.api.nvim_win_set_width(chat, chat_width)
    agents.sessions[fake_id] = nil
    vim.api.nvim_buf_delete(fake_buf, { force = true })
    vim.api.nvim_set_current_win(here)
    local mark = chat_bar:find('×', 1, true) or chat_bar:find('%S') or 1
    local chat_tab_col = mark > 1 and vim.fn.strdisplaywidth(chat_bar:sub(1, mark - 1)) or 0
    if not chat_bar:find('^%s') then
      chat_tab_col = chat_tab_col + math.max(0, vim.api.nvim_win_get_width(chat) - vim.fn.strdisplaywidth(chat_bar))
    end
    return {
      bar = bar,
      files = files,
      git_bar = git_bar,
      settings_bar = settings_bar,
      extensions_bar = extensions_bar,
      icon_bar = icon_bar,
      chat_bar = chat_bar,
      two_chat_bar = two_chat_bar,
      chat_icon_fill = hex(chat_icon_hl, 'bg'),
      chat_icon_fg = hex(chat_icon_hl, 'fg'),
      vert = vert,
      winbar_ul = not not wb.underline,
      sep_ul = not not sep.underline,
      fill = hex(wb, 'bg'),
      sep_fill = hex(sep, 'bg'),
      active_fill = hex(active, 'bg'),
      active_fg = hex(active, 'fg'),
      inactive_fill = hex(inactive, 'bg'),
      icon_fill = hex(icon_hl, 'bg'),
      icon_fg = hex(icon_hl, 'fg'),
      close_col = close_col,
      chat_tab_col = chat_tab_col,
      chat_right = not not chat_raw:find('%=', 1, true),
      chat_overflow_join = not not chat_raw:find('%#PaneTabJoinSep#%#PaneTabInactive#%1@v:lua.PaneTabCycle@', 1, true),
      chat_rev = not not (chat_bar:find('', 1, true) or chat_bar:find('', 1, true)),
      plus_first = (chat_bar:find('+', 1, true) or 99) < (chat_bar:find('×', 1, true) or 0),
      editor_left = not raw:find('%=', 1, true),
      active_icon_uses_tab = not not raw:find('@ %#PaneTabActive#', 1, true),
      padded_connected_tabs = raw:find('%T%#PaneTabActiveSep#', 1, true)
        and chat_raw:find('%#PaneTabActiveSep#%#PaneTabActive#', 1, true)
        and sidebar.winbar():find('%T%#SidebarTabActiveSep#', 1, true)
        and bar:find('×  ', 1, true)
        and files:find('Files  ', 1, true)
        and two_chat_bar:find(' ', 1, true),
      active_sep_fg = hex(vim.api.nvim_get_hl(0, { name = 'PaneTabActiveSep', link = false }), 'fg'),
      join_fg = hex(vim.api.nvim_get_hl(0, { name = 'PaneTabJoinSep', link = false }), 'fg'),
      join_bg = hex(vim.api.nvim_get_hl(0, { name = 'PaneTabJoinSep', link = false }), 'bg'),
      chat_join = not not two_chat_raw:find('%#PaneTabJoinSep#', 1, true),
      sidebar_join = not not git_raw:find('%#SidebarTabJoinSep#', 1, true),
      editor_solid_count = count(bar, ''),
      chat_solid_count = count(chat_bar, ''),
      two_chat_solid_count = count(two_chat_raw, ''),
      two_chat_hollow_count = count(two_chat_raw, ''),
      prev = prev,
      one = a,
      two = b,
      win = win,
    }
  ]])
  assert(
    tabs.bar:find('L one.lua ×', 1, true) and tabs.bar:find('L two.lua ×', 1, true),
    'tab bar should look like icon name ×  icon name ×  +, got: ' .. tabs.bar
  )
  assert(tabs.bar:find('', 1, true), 'active editor tab should use solid , got: ' .. tabs.bar)
  assert(tabs.bar:find('', 1, true), 'inactive editor tabs should use hollow , got: ' .. tabs.bar)
  assert(not tabs.bar:find(tabs.vert, 1, true), 'tab bar should not use pane │ dividers: ' .. tabs.bar)
  local plus = tabs.bar:find('+', 1, true)
  assert(plus, 'tab bar should keep +: ' .. tabs.bar)
  assert(not tabs.bar:sub(plus):find('×', 1, true), '× should sit inside each tab, not after +: ' .. tabs.bar)
  assert(
    tabs.icon_bar,
    'sidebar winbar should be  Files       /    Git    , got files='
      .. tabs.files
      .. ' git='
      .. tabs.git_bar
      .. ' settings='
      .. tabs.settings_bar
      .. ' extensions='
      .. tabs.extensions_bar
  )
  assert(
    eval([[
      require('modules.sidebar')
      local hl = vim.api.nvim_get_hl(0, { name = 'SidebarTabActive', link = false })
      local inactive = vim.api.nvim_get_hl(0, { name = 'SidebarTabInactive', link = false })
      local thin = vim.api.nvim_get_hl(0, { name = 'SidebarTabInactiveSep', link = false })
      local active_sep = vim.api.nvim_get_hl(0, { name = 'SidebarTabActiveSep', link = false })
      local function hex(n)
        return n and string.format('#%06x', n) or nil
      end
      return not require('modules.appearance').keeps_fill('WinBar')
        and require('modules.appearance').keeps_fill('SidebarTabActive')
        and require('modules.appearance').keeps_fill('PaneTabActive')
        and hex(hl.fg) == '#1d2021'
        and hex(hl.bg) == '#fabd2f'
        and hl.bold == true
        and hex(active_sep.fg) == hex(hl.bg)
        and not active_sep.bg
        and hex(inactive.fg) == '#a89984'
        and not inactive.bg
        and hex(thin.fg) == '#665c54'
        and not thin.bg
    ]]),
    'active sidebar tab should be yellow with black icon/text; inactive tabs stay transparent'
  )
  assert(tabs.files:find('', 1, true), 'active sidebar tab should use solid , got: ' .. tabs.files)
  assert(tabs.files:find('', 1, true), 'inactive sidebar tabs should use hollow , got: ' .. tabs.files)
  assert(not tabs.files:find('>', 1, true), 'sidebar tabs should not use >, got: ' .. tabs.files)
  assert(
    tabs.extensions_bar:find('', 1, true),
    'inactive tabs before Extensions should use , got: ' .. tabs.extensions_bar
  )
  assert(not tabs.files:find(tabs.vert, 1, true), 'sidebar tabs should not use pane │ dividers: ' .. tabs.files)
  assert(not tabs.files:find('×', 1, true), 'Files/Git tabs should not have close: ' .. tabs.files)
  assert(
    tabs.chat_bar:find('+', 1, true) and tabs.chat_bar:find('×', 1, true),
    'chat tab bar should keep + and in-tab ×: ' .. tabs.chat_bar
  )
  assert(
    tabs.chat_bar:find(codex_glyph, 1, true) and tabs.two_chat_bar:find(cursor_glyph, 1, true),
    'chat tabs should display custom brand glyphs for active and inactive sessions: ' .. tabs.two_chat_bar
  )
  assert(
    not tabs.chat_icon_fill and tabs.chat_icon_fg == '#38bdf8',
    'inactive chat tab brand glyph should keep brand color on the transparent bar, got '
      .. tostring(tabs.chat_icon_fg)
      .. ' / '
      .. tostring(tabs.chat_icon_fill)
  )
  assert(tabs.plus_first, 'agent + should sit before the chat tabs, got: ' .. tabs.chat_bar)
  assert(tabs.chat_rev, 'agent tabs should use reversed /, got: ' .. tabs.chat_bar)
  assert(tabs.padded_connected_tabs, 'tabs need internal padding and active points connected to their fills')
  assert(tabs.editor_solid_count == 1 and tabs.chat_solid_count <= 1, 'only active tabs should have a solid point')
  assert(
    tabs.two_chat_solid_count == 1 and tabs.two_chat_hollow_count >= 1,
    'an inactive agent beside the active agent must have a hollow point'
  )
  assert(tabs.active_sep_fg == '#fabd2f', 'active tab point should match the yellow tab fill')
  assert(
    not tabs.join_bg and tabs.join_fg == tabs.active_fill,
    'connector should taper the active fill into the background'
  )
  assert(tabs.chat_join and tabs.sidebar_join, 'agent and sidebar connectors should join active tabs')
  assert(not tabs.winbar_ul and not tabs.sep_ul, 'tab bar should not use a bright underline')
  assert(
    not tabs.fill
      and not tabs.sep_fill
      and tabs.active_fill == '#fabd2f'
      and tabs.active_fg == '#1d2021'
      and not tabs.inactive_fill,
    'only the active editor tab should have a yellow background and black text'
  )
  assert(
    not tabs.icon_fill and tabs.icon_fg == '#83a598',
    'inactive tab Devicons should keep type color on the transparent bar, got '
      .. tostring(tabs.icon_fg)
      .. ' / '
      .. tostring(tabs.icon_fill)
  )
  assert(tabs.active_icon_uses_tab, 'active editor tab icon should use the black-on-yellow tab highlight')
  assert(tabs.editor_left, 'editor tabs should stay on the left of the top bar')
  assert(tabs.chat_right, 'agent tabs should sit on the right of the top bar')
  assert(tabs.chat_overflow_join, 'active agent tab should connect to its overflow controls')
  assert(
    eval([[
      local sep = vim.api.nvim_get_hl(0, { name = 'WinSeparator', link = false })
      local fg = sep.fg and string.format('#%06x', sep.fg)
      return not require('modules.appearance').keeps_fill('WinSeparator')
        and not sep.bg and fg == require('modules.appearance').sep
    ]]),
    'pane gutters should be thin, muted, and transparent'
  )
  assert(tabs.close_col >= 0, 'tab bar should expose × on two.lua: ' .. tabs.bar)

  local tab_pos = request('nvim_win_get_position', tabs.win)
  request('nvim_input_mouse', 'left', 'press', '', 0, tab_pos[1], tab_pos[2] + tabs.close_col - 3)
  request('nvim_input_mouse', 'left', 'release', '', 0, tab_pos[1], tab_pos[2] + tabs.close_col - 3)
  wait_for('clicking the second editor tab', function()
    return request('nvim_win_get_buf', tabs.win) == tabs.two
  end)
  assert(
    eval("return require('modules.tabs').render():find('%#PaneTabJoinSep#', 1, true) ~= nil"),
    'clicking the second tab should connect its leading point to the yellow fill'
  )
  local overflow = eval([[
    local win = require('modules.tabs').editor_win()
    local width = vim.api.nvim_win_get_width(win)
    vim.api.nvim_win_set_width(win, 35)
    vim.cmd('redraw')
    local raw = require('modules.tabs').render()
    local bar = vim.api.nvim_eval_statusline(vim.wo[win].winbar, { use_winbar = true, winid = win }).str
    local mark = assert(bar:find('‹', 1, true), 'overflow navigation missing: ' .. bar)
    return { width = width, col = vim.fn.strdisplaywidth(bar:sub(1, mark - 1)), raw = raw }
  ]])
  local function assert_overflow(raw)
    assert(
      raw:find('%#PaneTabActiveSep#%#PaneTabInactive#%1@v:lua.PaneTabCycle@', 1, true)
        and raw:find('PaneTabCycle@ › %T%#PaneTabSep#', 1, true),
      'active point must touch its tab before the overflow controls: ' .. raw
    )
  end
  assert_overflow(overflow.raw)
  local overflow_pos = request('nvim_win_get_position', tabs.win)
  request('nvim_input_mouse', 'left', 'press', '', 0, overflow_pos[1], overflow_pos[2] + overflow.col)
  request('nvim_input_mouse', 'left', 'release', '', 0, overflow_pos[1], overflow_pos[2] + overflow.col)
  wait_for('clicking overflow navigation', function()
    return request('nvim_win_get_buf', tabs.win) ~= tabs.two
  end)
  assert_overflow(eval("return require('modules.tabs').render()"))
  request('nvim_win_set_width', tabs.win, overflow.width)
  request('nvim_win_set_buf', tabs.win, tabs.one)
  request('nvim_input_mouse', 'right', 'press', '', 0, tab_pos[1], tab_pos[2] + 4)
  request('nvim_input_mouse', 'right', 'release', '', 0, tab_pos[1], tab_pos[2] + 4)
  wait_for('right-clicking editor tab', function()
    return eval("return require('modules.context_menu').visible()")
  end)
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Close tab')]]),
    'editor tab right-click menu missing Close tab'
  )
  request('nvim_input', '<Esc>')
  wait_for('closing editor tab menu', function()
    return eval("return not require('modules.context_menu').visible()")
  end)
  eval([[
    local agents = require('modules.agents')
    local ids = vim.tbl_keys(agents.sessions)
    table.sort(ids)
    local pos = vim.api.nvim_win_get_position(agents.win)
    require('modules.context_menu').chat_tab(ids[1], { row = pos[1] + 1, col = pos[2] + 2 })
  ]])
  wait_for('right-clicking chat tab', function()
    return eval("return require('modules.context_menu').visible()")
  end)
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Close chat')]]),
    'chat tab right-click menu missing Close chat'
  )
  request('nvim_input', '<Esc>')
  wait_for('closing chat tab menu', function()
    return eval("return not require('modules.context_menu').visible()")
  end)
  request('nvim_input_mouse', 'left', 'press', '', 0, tab_pos[1], tab_pos[2] + tabs.close_col)
  request('nvim_input_mouse', 'left', 'release', '', 0, tab_pos[1], tab_pos[2] + tabs.close_col)
  wait_for('clicking × on two.lua to close that tab', function()
    return eval(string.format(
      [[
      local two, one = %d, %d
      return not vim.api.nvim_buf_is_valid(two)
        and vim.api.nvim_buf_is_valid(one)
        and vim.api.nvim_win_get_buf(%d) == one
    ]],
      tabs.two,
      tabs.one,
      tabs.win
    ))
  end)
  eval(string.format(
    [[
    local prev, one, two, win = %d, %d, %d, %d
    if vim.api.nvim_win_is_valid(win) and vim.api.nvim_buf_is_valid(prev) then
      vim.api.nvim_win_set_buf(win, prev)
    end
    for _, buf in ipairs({ one, two }) do
      if vim.api.nvim_buf_is_valid(buf) then
        vim.bo[buf].modified = false
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end
  ]],
    tabs.prev,
    tabs.one,
    tabs.two,
    tabs.win
  ))
  print('PASS: tab bar uses one solid active point, hollow inactive points, transparent fills, and thin pane borders')

  -- Regression: closing or switching tabs must not throw Vim:E211 when the
  -- replacement (or clicked) buffer's file was deleted on disk.
  local del_case = eval([[
    local tabs = require('modules.tabs')
    local win = tabs.editor_win()
    local prev = vim.api.nvim_win_get_buf(win)
    local hidden = {}
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if tabs.editor_buf(b) then
        hidden[#hidden + 1] = b
        vim.bo[b].buflisted = false
      end
    end
    local dir = vim.env.E2E_DIR .. '/deleted-tab-e211'
    vim.fn.mkdir(dir, 'p')
    local f_del1 = dir .. '/rules-one.ts'
    local f_keep1 = dir .. '/keep-one.ts'
    local f_del2 = dir .. '/rules-two.ts'
    local f_keep2 = dir .. '/keep-two.ts'
    local f_keep3 = dir .. '/keep-three.ts'
    local f_del3 = dir .. '/rules-three.ts'
    for _, f in ipairs({ f_del1, f_keep1, f_del2, f_keep2, f_keep3, f_del3 }) do
      vim.fn.writefile({ 'export const ok = true' }, f)
    end
    tabs.open(f_del1)
    local b_del1 = vim.api.nvim_get_current_buf()
    tabs.open(f_keep1)
    local b_keep1 = vim.api.nvim_get_current_buf()
    vim.uv.fs_unlink(f_del1)
    vim.v.errmsg = ''
    vim.cmd('redraw')
    local bar = vim.api.nvim_eval_statusline(vim.wo[win].winbar, { use_winbar = true, winid = win }).str
    local label_at = assert(bar:find('keep-one.ts', 1, true), 'keep-one.ts tab missing: ' .. bar)
    local close_at = assert(bar:find('×', label_at, true), 'keep-one.ts × missing: ' .. bar)
    return {
      win = win,
      prev = prev,
      hidden = hidden,
      dir = dir,
      b_del1 = b_del1,
      b_keep1 = b_keep1,
      f_del2 = f_del2,
      f_keep2 = f_keep2,
      f_keep3 = f_keep3,
      f_del3 = f_del3,
      close_col = vim.fn.strdisplaywidth(bar:sub(1, close_at - 1)),
    }
  ]])
  local del_pos = request('nvim_win_get_position', del_case.win)
  request('nvim_input_mouse', 'left', 'press', '', 0, del_pos[1], del_pos[2] + del_case.close_col)
  request('nvim_input_mouse', 'left', 'release', '', 0, del_pos[1], del_pos[2] + del_case.close_col)
  wait_for('closing keep-one.ts onto deleted rules-one.ts without E211', function()
    return eval(string.format(
      [[
      return not vim.api.nvim_buf_is_valid(%d)
        and vim.api.nvim_buf_is_valid(%d)
        and vim.api.nvim_win_get_buf(%d) == %d
    ]],
      del_case.b_keep1,
      del_case.b_del1,
      del_case.win,
      del_case.b_del1
    ))
  end)
  assert(
    eval([[return not vim.v.errmsg:find('E211', 1, true) and not vim.v.errmsg:find('E5108', 1, true)]]),
    'closing onto deleted-on-disk tab must not raise E211/E5108: ' .. eval('return vim.v.errmsg')
  )
  local del_case2 = eval(string.format(
    [[
    local tabs = require('modules.tabs')
    local win = %d
    tabs.open(%q)
    local b_del2 = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(b_del2, 0, 1, false, { 'export const edited = true' })
    tabs.open(%q)
    local b_keep2 = vim.api.nvim_get_current_buf()
    if vim.api.nvim_buf_is_valid(%d) then
      vim.api.nvim_buf_delete(%d, { force = true })
    end
    vim.uv.fs_unlink(%q)
    vim.v.errmsg = ''
    vim.cmd('redraw')
    local bar = vim.api.nvim_eval_statusline(vim.wo[win].winbar, { use_winbar = true, winid = win }).str
    local label_at = assert(bar:find('keep-two.ts', 1, true), 'keep-two.ts tab missing: ' .. bar)
    local close_at = assert(bar:find('×', label_at, true), 'keep-two.ts × missing: ' .. bar)
    return {
      b_del2 = b_del2,
      b_keep2 = b_keep2,
      close_col = vim.fn.strdisplaywidth(bar:sub(1, close_at - 1)),
    }
  ]],
    del_case.win,
    del_case.f_del2,
    del_case.f_keep2,
    del_case.b_del1,
    del_case.b_del1,
    del_case.f_del2
  ))
  request('nvim_input_mouse', 'left', 'press', '', 0, del_pos[1], del_pos[2] + del_case2.close_col)
  request('nvim_input_mouse', 'left', 'release', '', 0, del_pos[1], del_pos[2] + del_case2.close_col)
  wait_for('closing keep-two.ts onto modified deleted rules-two.ts without E211', function()
    return eval(string.format(
      [[
      return not vim.api.nvim_buf_is_valid(%d)
        and vim.api.nvim_buf_is_valid(%d)
        and vim.api.nvim_win_get_buf(%d) == %d
        and vim.bo[%d].modified == true
    ]],
      del_case2.b_keep2,
      del_case2.b_del2,
      del_case.win,
      del_case2.b_del2,
      del_case2.b_del2
    ))
  end)
  assert(
    eval(
      string.format(
        [[
      local tabs = require('modules.tabs')
      local win = %d
      local b_del2 = %d
      assert(not vim.v.errmsg:find('E211', 1, true) and not vim.v.errmsg:find('E5108', 1, true), vim.v.errmsg)
      assert(vim.b[b_del2].missing_file_notified == true, 'missing file should notify once')
      -- Clicking a deleted-file tab and running :q onto it must both stay error-free.
      tabs.open(%q)
      local b_keep3 = vim.api.nvim_get_current_buf()
      _G.EditorTabClick(b_del2, 1, 'l')
      assert(vim.api.nvim_win_get_buf(win) == b_del2, 'EditorTabClick should show deleted-file buffer')
      _G.EditorTabClick(b_keep3, 1, 'l')
      vim.v.errmsg = ''
      vim.cmd('q')
      local cur_win = tabs.editor_win()
      assert(cur_win and vim.api.nvim_win_get_buf(cur_win) == b_del2, ':q should keep editor pane on deleted-file tab')
      assert(not vim.v.errmsg:find('E211', 1, true) and not vim.v.errmsg:find('E5108', 1, true), vim.v.errmsg)
      -- Defense-in-depth: tabs.set_buf survives E211 even if FileChangedShell is ignored.
      tabs.open(%q)
      local b_del3 = vim.api.nvim_get_current_buf()
      tabs.set_buf(cur_win, b_del2)
      vim.uv.fs_unlink(%q)
      local prev_ei = vim.o.eventignore
      vim.o.eventignore = 'FileChangedShell'
      local ok, res = pcall(tabs.set_buf, cur_win, b_del3)
      vim.o.eventignore = prev_ei
      assert(ok and res == true and vim.api.nvim_win_get_buf(cur_win) == b_del3, 'set_buf must survive E211 under eventignore')
      -- Restore original editor buffers and clean up temp files.
      for _, b in ipairs(%s) do
        if vim.api.nvim_buf_is_valid(b) then
          vim.bo[b].buflisted = true
        end
      end
      if vim.api.nvim_win_is_valid(cur_win) and vim.api.nvim_buf_is_valid(%d) then
        tabs.set_buf(cur_win, %d)
      end
      for _, b in ipairs({ b_del2, b_keep3, b_del3 }) do
        if vim.api.nvim_buf_is_valid(b) then
          vim.bo[b].modified = false
          vim.api.nvim_buf_delete(b, { force = true })
        end
      end
      vim.fn.delete(%q, 'rf')
      vim.v.errmsg = ''
      return true
    ]],
        del_case.win,
        del_case2.b_del2,
        del_case.f_keep3,
        del_case.f_del3,
        del_case.f_del3,
        vim.inspect(del_case.hidden),
        del_case.prev,
        del_case.prev,
        del_case.dir
      )
    ),
    'deleted-on-disk tab close, click, :q, and set_buf fallback must succeed without E211'
  )
  editor = eval("return require('modules.tabs').editor_win()")
  print('PASS: closing and switching tabs onto files deleted on disk avoids Vim:E211')

  local function click(win)
    local pos = request('nvim_win_get_position', win)
    -- The first screen row is the winbar; click the content below it.
    request('nvim_input_mouse', 'left', 'press', '', 0, pos[1] + 2, pos[2] + 2)
    request('nvim_input_mouse', 'left', 'release', '', 0, pos[1] + 2, pos[2] + 2)
  end

  click(chat)
  wait_for('mouse focus and terminal input', function()
    return request('nvim_get_current_win') == chat and request('nvim_get_mode').mode == 't'
  end)

  -- Esc must reach the fake CLI as 0x1b and must not leave terminal-input mode.
  local function escape_reaches(name)
    request('nvim_input', '<Esc>')
    wait_for('Escape reaching ' .. name, function()
      local f = io.open(vim.env.E2E_DIR .. '/' .. name .. '-input', 'rb')
      if not f then
        return false
      end
      local input = f:read('*a')
      f:close()
      return input == '\27'
    end)
  end

  escape_reaches('codex')
  assert(request('nvim_get_mode').mode == 't', 'Escape left terminal input')
  click(editor)
  wait_for('mouse focus returning to editor', function()
    return request('nvim_get_current_win') == editor
  end)
  click(chat)
  wait_for('mouse focus returning to chat', function()
    return request('nvim_get_current_win') == chat and request('nvim_get_mode').mode == 't'
  end)
  request('nvim_input', '<C-\\><C-n>')
  wait_for('leaving terminal input', function()
    return request('nvim_get_mode').mode ~= 't'
  end)
  vim.wait(600)
  click(chat)
  wait_for('clicking the current chat restores input', function()
    return request('nvim_get_mode').mode == 't'
  end)
  -- Regression: drag-selecting in chat must keep Visual mode without refocusing
  -- terminal input, scrolled-up clicks must not yank the viewport back down,
  -- and clicking the chat tab or pressing Enter in Normal mode must refocus input.
  local function drag_chat(win)
    local pos = request('nvim_win_get_position', win)
    request('nvim_input_mouse', 'left', 'press', '', 0, pos[1] + 2, pos[2] + 1)
    vim.wait(20)
    request('nvim_input_mouse', 'left', 'drag', '', 0, pos[1] + 2, pos[2] + 6)
    vim.wait(20)
    request('nvim_input_mouse', 'left', 'release', '', 0, pos[1] + 2, pos[2] + 6)
  end

  eval([[
    local a = require('modules.agents')
    local s = a.sessions[vim.b.chat_id]
    vim.bo[s.buf].modifiable = true
    vim.api.nvim_buf_set_lines(s.buf, 0, -1, false, { 'agent line 1', 'agent line 2', 'agent line 3' })
    vim.bo[s.buf].modifiable = false
  ]])
  click(editor)
  wait_for('editor focus before chat drag select', function()
    return request('nvim_get_current_win') == editor
  end)
  drag_chat(chat)
  wait_for('drag selection in chat stays in Visual mode', function()
    local m = request('nvim_get_mode').mode
    return request('nvim_get_current_win') == chat and (m == 'v' or m == 'V' or m == '\22')
  end)
  vim.wait(100)
  assert(request('nvim_get_mode').mode ~= 't', 'drag selection in chat must not redirect back to terminal input')
  eval(string.format('_G.ChatTabClick(%d, 0, "l")', eval('return vim.b.chat_id')))
  wait_for('chat tab click clears Visual mode and restores input', function()
    return request('nvim_get_mode').mode == 't'
  end)
  request('nvim_input', '<C-\\><C-n>')
  wait_for('normal mode before CR refocus', function()
    return request('nvim_get_mode').mode == 'n'
  end)
  request('nvim_input', '<CR>')
  wait_for('Enter in chat normal mode restores input', function()
    return request('nvim_get_mode').mode == 't'
  end)

  -- Regression: scrolled-up chat selection and clicks must stay scrolled up.
  eval([[
    local a = require('modules.agents')
    local id = vim.b.chat_id
    local s = a.sessions[id]
    local lines = {}
    for i = 1, 80 do lines[i] = 'output line ' .. i end
    vim.bo[s.buf].modifiable = true
    vim.api.nvim_buf_set_lines(s.buf, 0, -1, false, lines)
    vim.bo[s.buf].modifiable = false
  ]])
  wait_for('terminal scrollback populated', function()
    return eval('return vim.fn.line("$") >= 60')
  end)
  request('nvim_input', '<C-\\><C-n>')
  wait_for('normal mode before scrolling up', function()
    return request('nvim_get_mode').mode == 'n'
  end)
  eval('vim.api.nvim_win_set_cursor(0, { 5, 0 }); vim.cmd("normal! zt")')
  local top_before = eval('return vim.fn.winsaveview().topline')
  assert(eval('return vim.fn.line("w$") < vim.fn.line("$")'), 'chat should be scrolled up')
  click(chat)
  vim.wait(100)
  assert(request('nvim_get_mode').mode ~= 't', 'regular click while scrolled up must not jump back to input')
  assert(
    eval('return vim.fn.winsaveview().topline') == top_before,
    'regular click while scrolled up must keep scroll position'
  )
  drag_chat(chat)
  wait_for('drag selection while scrolled up stays in Visual mode', function()
    local m = request('nvim_get_mode').mode
    return m == 'v' or m == 'V' or m == '\22'
  end)
  assert(
    eval('return vim.fn.winsaveview().topline') == top_before,
    'drag selection while scrolled up must keep scroll position'
  )
  eval(string.format('_G.ChatTabClick(%d, 0, "l")', eval('return vim.b.chat_id')))
  wait_for('tab click from scrolled-up Visual mode focuses input', function()
    return request('nvim_get_mode').mode == 't'
  end)

  eval("require('modules.agents').show(2)")
  wait_for('second chat input', function()
    return eval('return vim.b.chat_id') == 2 and request('nvim_get_mode').mode == 't'
  end)
  escape_reaches('agent')
  print('PASS: local chat config, mouse focus, Escape delivery and terminal mode')

  -- Regression: Ctrl+O jumplist navigation must not apply in the agents sidebar
  -- (must not replace chat with an editor file or another chat, or jump inside
  -- chat in normal/visual mode), while terminal mode still forwards ^O to the CLI
  -- and mid-editor Ctrl+O keeps working without leaking chat buffers.
  request('nvim_input', '<C-\\><C-n>')
  wait_for('normal mode before preparing Ctrl+O scenario', function()
    return request('nvim_get_mode').mode == 'n'
  end)
  local ctrl_o = eval([[
    local editor = require('modules.tabs').editor_win()
    local prev = vim.api.nvim_win_get_buf(editor)
    vim.api.nvim_set_current_win(editor)
    vim.cmd('edit ' .. vim.fn.fnameescape(vim.env.E2E_DIR .. '/repo/app.ts'))
    local buf_a = vim.api.nvim_get_current_buf()
    vim.cmd('edit ' .. vim.fn.fnameescape(vim.env.E2E_DIR .. '/repo/lib.rs'))
    local buf_b = vim.api.nvim_get_current_buf()
    -- Re-open the agents sidebar from an editor with a populated jumplist, then
    -- switch chat tabs so both editor and prior chat buffers would have entered
    -- the sidebar jumplist without keepjumps/clearjumps.
    vim.cmd('SidebarHideRight')
    vim.cmd('SidebarHideRight')
    local agents = require('modules.agents')
    agents.show(1)
    agents.show(2)
    local win = agents.win
    return {
      prev = prev,
      buf_a = buf_a,
      buf_b = buf_b,
      chat_win = win,
      chat_buf = vim.api.nvim_win_get_buf(win),
      chat_jumps = #vim.fn.getjumplist(win)[1],
    }
  ]])
  chat = ctrl_o.chat_win
  assert(ctrl_o.chat_jumps == 0, 'agents sidebar jumplist should stay empty, got ' .. tostring(ctrl_o.chat_jumps))
  wait_for('second chat terminal input before Ctrl+O check', function()
    return request('nvim_get_current_win') == chat and request('nvim_get_mode').mode == 't'
  end)
  request('nvim_input', '<C-\\><C-n>')
  wait_for('normal mode in chat before Ctrl+O check', function()
    return request('nvim_get_mode').mode == 'n'
  end)
  -- Create an intra-buffer jump inside the chat buffer (line 1 -> line 10), then press Ctrl+O.
  eval([[
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd('normal! 10G')
  ]])
  local chat_line_before = eval('return vim.api.nvim_win_get_cursor(0)[1]')
  assert(chat_line_before > 1, 'expected intra-buffer jump motion in chat, got line ' .. tostring(chat_line_before))
  request('nvim_input', '<C-o>')
  request('nvim_input', '2<C-o>')
  assert(
    eval('return vim.api.nvim_get_current_win()') == chat,
    'Ctrl+O in agents sidebar must stay in the agents window'
  )
  assert(
    eval('return vim.api.nvim_win_get_buf(0)') == ctrl_o.chat_buf,
    'Ctrl+O in agents sidebar must not switch away from the active chat buffer'
  )
  assert(
    eval("return require('modules.agents').active") == 2,
    'Ctrl+O in agents sidebar must keep the active chat session'
  )
  assert(request('nvim_get_mode').mode == 'n', 'Ctrl+O in chat normal mode must keep normal mode')
  assert(
    eval('return vim.api.nvim_win_get_cursor(0)[1]') == chat_line_before,
    'Ctrl+O in chat normal mode must not jump cursor within the chat buffer'
  )
  request('nvim_input', 'v<C-o><Esc>')
  assert(
    eval('return vim.api.nvim_get_current_win()') == chat
      and eval('return vim.api.nvim_win_get_buf(0)') == ctrl_o.chat_buf
      and request('nvim_get_mode').mode == 'n',
    'Ctrl+O in chat visual mode must remain on the same chat buffer'
  )
  -- Refocus from the editor to enter chat input, then verify CLI Ctrl+O.
  click(editor)
  wait_for('editor focus before refocusing chat input', function()
    return request('nvim_get_current_win') == editor
  end)
  click(chat)
  wait_for('terminal mode in chat before terminal Ctrl+O check', function()
    return request('nvim_get_current_win') == chat and request('nvim_get_mode').mode == 't'
  end)
  request('nvim_input', '<C-o>')
  wait_for('Ctrl+O reaching agent CLI in terminal mode', function()
    local f = io.open(vim.env.E2E_DIR .. '/agent-input', 'rb')
    if not f then
      return false
    end
    local input = f:read('*a')
    f:close()
    return input:find('\15', 1, true) ~= nil
  end)
  assert(
    request('nvim_get_current_win') == chat
      and request('nvim_win_get_buf', chat) == ctrl_o.chat_buf
      and eval("return require('modules.agents').active") == 2
      and request('nvim_get_mode').mode == 't',
    'terminal-mode Ctrl+O must stay in terminal mode on the active chat'
  )
  -- Mid-editor Ctrl+O keeps working normally across editor files.
  click(editor)
  wait_for('editor focus before editor Ctrl+O check', function()
    return request('nvim_get_current_win') == editor and request('nvim_get_mode').mode == 'n'
  end)
  request('nvim_input', '<C-o>')
  wait_for('editor Ctrl+O jumping back to app.ts', function()
    return request('nvim_win_get_buf', editor) == ctrl_o.buf_a
  end)
  -- Recreating the editor pane from the agents sidebar must not leak chat buffers into the editor jumplist.
  local recreated = eval(string.format(
    [[
    local prev, buf_a, buf_b = %d, %d, %d
    local ed = require('modules.tabs').editor_win()
    vim.api.nvim_win_close(ed, true)
    local new_ed = require('modules.tabs').ensure()
    local jumps = vim.fn.getjumplist(new_ed)[1]
    local leaked_chat = false
    local agents = require('modules.agents')
    for _, item in ipairs(jumps) do
      if item.bufnr and vim.api.nvim_buf_is_valid(item.bufnr) and agents.is_chat(item.bufnr) then
        leaked_chat = true
      end
    end
    if vim.api.nvim_buf_is_valid(prev) then
      vim.api.nvim_win_set_buf(new_ed, prev)
    end
    for _, b in ipairs({ buf_a, buf_b }) do
      if b ~= prev and vim.api.nvim_buf_is_valid(b) then
        vim.bo[b].modified = false
        vim.api.nvim_buf_delete(b, { force = true })
      end
    end
    vim.api.nvim_set_current_win(new_ed)
    vim.cmd.stopinsert()
    return { leaked_chat = leaked_chat, editor = new_ed, chat = agents.win }
  ]],
    ctrl_o.prev,
    ctrl_o.buf_a,
    ctrl_o.buf_b
  ))
  editor = recreated.editor
  chat = recreated.chat
  assert(not recreated.leaked_chat, 'recreating the editor pane must not leak chat buffers into its jumplist')
  print('PASS: Ctrl+O is disabled in the agents sidebar and does not leak chat jumps')

  click(editor)
  wait_for('editor focus before horizontal scroll', function()
    return request('nvim_get_current_win') == editor
  end)
  eval([[
    local win = require('modules.tabs').editor_win()
    local buf = vim.api.nvim_win_get_buf(win)
    vim.b[buf]._e2e_horiz = {
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      modified = vim.bo[buf].modified,
    }
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { string.rep('W', 240) })
    vim.api.nvim_win_set_cursor(win, { 1, 0 })
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ leftcol = 0, lnum = 1, col = 0 })
    end)
  ]])
  assert(eval("return vim.o.mouse:find('a', 1, true)") ~= nil, 'mouse must accept wheel events')
  assert(eval('return vim.o.wrap') == false, 'wrap must be off or the view cannot move sideways')
  assert(eval('return vim.o.sidescroll') == 1, 'sidescroll should move one column at a time')
  assert(
    eval('return vim.o.sidescrolloff') == 0,
    'sidescrolloff must be 0 or the wheel cannot move leftcol at column 0'
  )
  assert(
    eval("return vim.wo[require('modules.tabs').editor_win()].sidescrolloff") == 0,
    'mid editor sidescrolloff must be 0 so zl/wheel can move the view'
  )
  assert(
    eval("return vim.wo[require('modules.tabs').editor_win()].wrap") == false,
    'mid editor must disable wrap so the side wheel can move sideways'
  )
  assert(
    eval("return type(vim.fn.maparg('<ScrollWheelRight>', 'n', false, true).callback)") == 'function',
    'ScrollWheelRight must scroll leftcol, not type zh/zl'
  )
  assert(
    eval("return type(vim.fn.maparg('<A-ScrollWheelDown>', 'n', false, true).callback)") == 'function',
    'Option+vertical wheel must scroll sideways (Warp keeps Shift+wheel)'
  )
  assert(
    eval([[
      local h = require('modules.hscroll')
      return type(h.scroll) == 'function'
        and type(h.socket_dir()) == 'string'
        and h.socket_dir():find('nvim-setup-hscroll', 1, true)
        and h.interactive() == false
        and h.listen() == nil
        and h.ensure_worker() == false
    ]]),
    'hscroll RPC helper must exist and stay off in e2e'
  )
  local editor_pos = request('nvim_win_get_position', editor)
  eval("require('modules.hscroll').scroll(1)")
  wait_for('hscroll helper', function()
    return eval([[
      local win = require('modules.tabs').editor_win()
      return vim.api.nvim_win_call(win, function()
        return vim.fn.winsaveview().leftcol
      end) > 0
    ]])
  end)
  eval([[
    local win = require('modules.tabs').editor_win()
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ leftcol = 0, lnum = 1, col = 0 })
    end)
  ]])
  local sock = eval("return require('modules.hscroll').listen({ force = true })")
  assert(type(sock) == 'string' and sock:match('/%d+%.sock$'), 'forced hscroll listen must publish a pid socket')
  local rpc = vim
    .system({
      vim.v.progpath,
      '--headless',
      '--server',
      sock,
      '--remote-expr',
      [[luaeval("require('modules.hscroll').scroll(1)")]],
    }, { text = true, timeout = 4000 })
    :wait()
  assert(rpc.code == 0, 'worker-style --remote-expr must reach the child Neovim')
  wait_for('hscroll worker RPC', function()
    return eval([[
      local win = require('modules.tabs').editor_win()
      return vim.api.nvim_win_call(win, function()
        return vim.fn.winsaveview().leftcol
      end) > 0
    ]])
  end)
  eval("require('modules.hscroll').stop()")
  eval([[
    local win = require('modules.tabs').editor_win()
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ leftcol = 0, lnum = 1, col = 0 })
    end)
  ]])
  request('nvim_input_mouse', 'wheel', 'right', '', 0, editor_pos[1] + 2, editor_pos[2] + 2)
  wait_for('horizontal wheel', function()
    return eval([[
      local win = require('modules.tabs').editor_win()
      return vim.api.nvim_win_call(win, function()
        return vim.fn.winsaveview().leftcol
      end) > 0
    ]])
  end)
  eval([[
    local win = require('modules.tabs').editor_win()
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ leftcol = 0, lnum = 1, col = 0 })
    end)
  ]])
  request('nvim_input_mouse', 'wheel', 'down', 'A', 0, editor_pos[1] + 2, editor_pos[2] + 2)
  wait_for('option+wheel', function()
    return eval([[
      local win = require('modules.tabs').editor_win()
      return vim.api.nvim_win_call(win, function()
        return vim.fn.winsaveview().leftcol
      end) > 0
    ]])
  end)
  eval([[
    local win = require('modules.tabs').editor_win()
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ leftcol = 0, lnum = 1, col = 0 })
    end)
  ]])
  click(chat)
  wait_for('chat pointer before editor wheel', function()
    return request('nvim_get_current_win') == chat
  end)
  request('nvim_input', '<C-\\><C-n>')
  wait_for('leave chat before editor wheel', function()
    return request('nvim_get_mode').mode ~= 't'
  end)
  eval("vim.api.nvim_set_current_win(require('modules.tabs').editor_win())")
  request('nvim_input', '<ScrollWheelRight>')
  wait_for('wheel after chat pointer still scrolls editor', function()
    return eval([[
      local win = require('modules.tabs').editor_win()
      return vim.api.nvim_win_call(win, function()
        return vim.fn.winsaveview().leftcol
      end) > 0
    ]])
  end)
  eval([[
    local win = require('modules.tabs').editor_win()
    local buf = vim.api.nvim_win_get_buf(win)
    local saved = vim.b[buf]._e2e_horiz
    if saved then
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, saved.lines)
      vim.bo[buf].modified = saved.modified
      vim.b[buf]._e2e_horiz = nil
    end
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ leftcol = 0, lnum = 1, col = 0 })
    end)
  ]])

  eval("require('modules.sidebar').settings()")
  wait_for('settings sidebar for horizontal scroll', function()
    return eval('return vim.bo.filetype') == 'setup-settings'
  end)
  local side = eval([[
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'setup-settings' then
        return win
      end
    end
    return 0
  ]])
  assert(side ~= 0, 'left sidebar must be open for horizontal scroll')
  eval(string.format(
    [[
      local win = %d
      local buf = vim.api.nvim_win_get_buf(win)
      vim.b[buf]._e2e_side_horiz = {
        lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
        modified = vim.bo[buf].modifiable,
        wrap = vim.wo[win].wrap,
      }
      vim.bo[buf].modifiable = true
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { string.rep('S', 240) })
      vim.wo[win].wrap = false
      vim.api.nvim_win_set_cursor(win, { 1, 0 })
      vim.api.nvim_win_call(win, function()
        vim.fn.winrestview({ leftcol = 0, lnum = 1, col = 0 })
      end)
    ]],
    side
  ))
  local side_pos = request('nvim_win_get_position', side)
  request('nvim_input_mouse', 'wheel', 'right', '', 0, side_pos[1] + 2, side_pos[2] + 2)
  wait_for('sidebar horizontal wheel', function()
    return eval(string.format(
      [[
        return vim.api.nvim_win_call(%d, function()
          return vim.fn.winsaveview().leftcol
        end) > 0
      ]],
      side
    ))
  end)
  eval(string.format(
    [[
      local win = %d
      local buf = vim.api.nvim_win_get_buf(win)
      local saved = vim.b[buf]._e2e_side_horiz
      if saved then
        vim.bo[buf].modifiable = true
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, saved.lines)
        vim.bo[buf].modifiable = saved.modified
        vim.wo[win].wrap = saved.wrap
        vim.b[buf]._e2e_side_horiz = nil
      end
      vim.api.nvim_win_call(win, function()
        vim.fn.winrestview({ leftcol = 0, lnum = 1, col = 0 })
      end)
    ]],
    side
  ))
  eval("require('modules.settings').close()")
  click(editor)
  wait_for('editor focus after sidebar scroll', function()
    return request('nvim_get_current_win') == editor
  end)
  print('PASS: side wheel scrolls the mid editor and left sidebar horizontally')

  -- Process exit (Ctrl+C in the CLI) must close that chat tab, not leave "(exited)".
  local closed_id = eval("return require('modules.agents').active")
  local closed_buf = eval(string.format('return require("modules.agents").sessions[%d].buf', closed_id))
  eval(string.format('vim.fn.jobstop(require("modules.agents").sessions[%d].job)', closed_id))
  wait_for('exited agent chat tab to close', function()
    return eval(string.format(
      [[
      local a = require('modules.agents')
      return a.sessions[%d] == nil
        and not vim.api.nvim_buf_is_valid(%d)
        and vim.tbl_count(a.sessions) == 1
        and a.win ~= nil
        and vim.api.nvim_win_is_valid(a.win)
        and a.active ~= %d
        and a.sessions[a.active] ~= nil
        and vim.api.nvim_win_get_buf(a.win) == a.sessions[a.active].buf
    ]],
      closed_id,
      closed_buf,
      closed_id
    ))
  end)
  print('PASS: agent process exit closes the chat tab')

  eval("require('modules.agents').new('cursor')")
  local close_test_id = eval("return require('modules.agents').active")
  local close_test = eval([[
    local win = require('modules.agents').win
    local text = vim.api.nvim_eval_statusline(vim.api.nvim_get_option_value('winbar', { win = win }),
      { use_winbar = true, winid = win }).str
    local mark = assert(text:find('×', 1, true), 'agent close button missing')
    local label = assert(text:find('Agent', mark + #'×', true), 'agent label must follow the close button')
    local col = vim.fn.strdisplaywidth(text:sub(1, mark - 1))
    if not text:find('^%s') then col = col + math.max(0, vim.api.nvim_win_get_width(win) - vim.fn.strdisplaywidth(text)) end
    return { win = win, col = col, text = text, label = label }
  ]])
  local close_pos = request('nvim_win_get_position', close_test.win)
  request('nvim_input_mouse', 'left', 'press', '', 0, close_pos[1], close_pos[2] + close_test.col)
  request('nvim_input_mouse', 'left', 'release', '', 0, close_pos[1], close_pos[2] + close_test.col)
  wait_for('left-side agent close button', function()
    return eval(string.format('return require("modules.agents").sessions[%d] == nil', close_test_id))
  end)

  eval("require('modules.agents').new('cursor')")
  wait_for('extra agent tab', function()
    return eval('return vim.tbl_count(require("modules.agents").sessions) == 2')
  end)
  local leftover_id = eval("return require('modules.agents').active")
  local leftover_buf = eval(string.format('return require("modules.agents").sessions[%d].buf', leftover_id))
  eval(string.format('require("modules.agents").sessions[%d].exited = true', leftover_id))
  eval(string.format('require("modules.agents").show(%d)', leftover_id))
  wait_for('clicking an exited chat tab to close it', function()
    return eval(string.format(
      [[
      local a = require('modules.agents')
      return a.sessions[%d] == nil and not vim.api.nvim_buf_is_valid(%d)
    ]],
      leftover_id,
      leftover_buf
    ))
  end)
  print('PASS: clicking an exited chat tab closes it')

  local right_hide = eval([[
    local agents = require('modules.agents')
    local before = agents.win and vim.api.nvim_win_is_valid(agents.win)
    local active = agents.active
    vim.cmd('SidebarHideRight')
    local hidden = not (agents.win and vim.api.nvim_win_is_valid(agents.win))
    local active_while_hidden = agents.active
    vim.cmd('SidebarHideRight')
    local restored = agents.win and vim.api.nvim_win_is_valid(agents.win)
    vim.api.nvim_set_current_win(require('modules.tabs').editor_win())
    vim.cmd.stopinsert()
    return {
      before = before,
      hidden = hidden,
      restored = restored,
      active = active,
      active_while_hidden = active_while_hidden,
    }
  ]])
  assert(right_hide.before, 'right sidebar should be visible before hide')
  assert(right_hide.hidden, 'SidebarHideRight should hide the right sidebar')
  assert(right_hide.restored, 'SidebarHideRight again should restore the right sidebar')
  assert(
    right_hide.active == right_hide.active_while_hidden,
    'hiding the right sidebar should keep the active chat session alive'
  )
  print('PASS: right sidebar hide key keeps chat sessions running')

  eval("require('modules.agents').new('cursor')")
  wait_for('orphan agent tab', function()
    return eval('return vim.tbl_count(require("modules.agents").sessions) >= 2')
  end)
  local orphan_id = eval("return require('modules.agents').active")
  local orphan_buf = eval(string.format('return require("modules.agents").sessions[%d].buf', orphan_id))
  eval(string.format(
    [[
    local a = require('modules.agents')
    local id, buf = %d, %d
    a.sessions[id].exited = true
    a.sessions[id] = nil
    vim.api.nvim_set_current_win(a.win)
    vim.api.nvim_win_set_buf(a.win, buf)
    vim.cmd.startinsert()
  ]],
    orphan_id,
    orphan_buf
  ))
  request('nvim_input', '<C-w>')
  wait_for('Ctrl-W to close an orphan exited chat', function()
    return eval(string.format('return not vim.api.nvim_buf_is_valid(%d)', orphan_buf))
  end)
  print('PASS: Ctrl-W closes a leftover exited chat tab')

  request('nvim_set_current_win', editor)
  eval([[
    local session = require('modules.session')
    local dir = session.dir()
    assert(dir:find('nvim-setup-sessions', 1, true), 'session dir should be under nvim-setup-sessions')
    assert(not dir:find(vim.fn.getcwd(), 1, true), 'session dir must hash cwd, not embed the path')
    vim.cmd.enew()
    local unnamed = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(unnamed, 0, -1, true, { 'unsaved hello' })
    local named_path = vim.fn.tempname()
    vim.fn.writefile({ 'original' }, named_path)
    vim.cmd.edit(vim.fn.fnameescape(named_path))
    local named = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(named, 0, -1, true, { 'changed' })
    assert(vim.o.swapfile == false, 'swapfile must stay off so ATTENTION does not interrupt session restore')
    assert(vim.bo[unnamed].swapfile == false, 'unnamed editor buffers must not create swap files')
    assert(vim.bo[named].swapfile == false, 'named editor buffers must not create swap files')
    assert(vim.bo[unnamed].modified, 'unnamed buffer should be modified before save')
    assert(vim.bo[named].modified, 'named buffer should be modified before save')
    assert(vim.api.nvim_buf_get_name(named) ~= '', 'named buffer should have a path')
    assert(session.save(), 'session save should succeed with a UI')
    local data = session.load()
    assert(data and data.editor and data.editor.tabs, 'session.json should list editor tabs')
    local found_unnamed, found_named
    for _, tab in ipairs(data.editor.tabs) do
      if tab.modified and tab.uuid and tab.path == '' then found_unnamed = tab end
      if tab.modified and tab.uuid and tab.path ~= '' then found_named = tab end
    end
    assert(found_unnamed and found_unnamed.uuid, 'modified unnamed buffer needs a snapshot uuid')
    assert(found_named and found_named.uuid, 'modified named buffer needs a snapshot uuid')
    vim.api.nvim_buf_delete(unnamed, { force = true })
    vim.api.nvim_buf_delete(named, { force = true })
    session.restore_editor(data)
    local restored_unnamed, restored_named
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buflisted and vim.bo[buf].buftype == '' then
        local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, true)
        if lines[1] == 'unsaved hello' then restored_unnamed = buf end
        if lines[1] == 'changed' then restored_named = buf end
      end
    end
    assert(restored_unnamed and vim.bo[restored_unnamed].modified, 'unnamed unsaved buffer should restore modified')
    assert(restored_named and vim.bo[restored_named].modified, 'named unsaved buffer should restore modified')
    assert(vim.o.swapfile == false, 'session restore must leave swapfile off')
    assert(vim.bo[restored_unnamed].swapfile == false, 'restored unnamed buffers must not create swap files')
    assert(vim.bo[restored_named].swapfile == false, 'restored named buffers must not create swap files')
    local before = table.concat(vim.fn.readfile(session.file()), '\n')
    vim.env.NVIM_CLEAN = '1'
    assert(session.clean(), 'NVIM_CLEAN=1 should mark a clean launch')
    assert(session.restore() == false, 'clean launch must skip restore')
    assert(vim.o.swapfile == false, 'clean launch must still disable swap files')
    local chats = vim.tbl_count(require('modules.agents').sessions)
    session.save()
    assert(table.concat(vim.fn.readfile(session.file()), '\n') == before, 'clean launch must not clobber the session')
    assert(vim.tbl_count(require('modules.agents').sessions) == chats, 'clean restore must not spawn chats')
    vim.env.NVIM_CLEAN = nil
  ]])

  eval([[
    vim.cmd.cd(vim.fn.fnameescape(vim.env.E2E_DIR .. '/repo'))
    local tree_win
    package.loaded['nvim-tree.api'] = { tree = {
      close = function() if tree_win and vim.api.nvim_win_is_valid(tree_win) then vim.api.nvim_win_close(tree_win, true) end end,
      open = function()
        if tree_win and vim.api.nvim_win_is_valid(tree_win) then
          vim.api.nvim_set_current_win(tree_win)
          return
        end
        vim.cmd('topleft vsplit')
        tree_win = vim.api.nvim_get_current_win()
        local buf = vim.api.nvim_create_buf(false, true)
        vim.bo[buf].filetype = 'NvimTree'
        vim.api.nvim_win_set_buf(tree_win, buf)
      end,
    } }
    package.loaded['nvim-web-devicons'] = package.loaded['nvim-web-devicons'] or {
      setup = function() end,
      get_icon = function(_, ext)
        local icons = { txt = 'T', ts = 'S', rs = 'R' }
        return icons[ext or ''] or 'F', 'DevIconTest'
      end,
    }
    local system = vim.system
    vim.system = function(_, _, cb) vim.defer_fn(function() cb({ code = 0, stdout = '/late\n' }) end, 300) end
    local sidebar = require('modules.sidebar')
    sidebar.git()
    assert(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find('Loading', 1, true), 'loading indicator missing')
    sidebar.files()
    vim.system = system
  ]])
  vim.wait(500)
  assert(eval("return require('modules.sidebar').view") == 'files', 'late Git result reopened the sidebar')
  eval("require('modules.sidebar').git()")
  wait_for('Git changes', function()
    return eval([[
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local buf = vim.api.nvim_win_get_buf(win)
        if vim.bo[buf].filetype == 'git-changes'
          and table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n'):find('changed file.txt', 1, true) then
          return true
        end
      end
      return false
    ]])
  end)
  assert(
    eval([[
    local want = require('modules.sidebar').width()
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'git-changes' then
        return vim.api.nvim_win_get_width(win) == want and want == math.max(1, math.floor(vim.o.columns * 0.20))
      end
    end
    return false
  ]]),
    'Git sidebar should be 20% of the editor width'
  )
  assert(
    eval([[
    local want = require('modules.sidebar').log_height()
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'git-log' then
        return vim.api.nvim_win_get_height(win) == want and want == math.max(3, math.floor(vim.o.lines * 0.30))
      end
    end
    return false
  ]]),
    'Git log pane should be 30% of the editor height'
  )
  local gen = eval("return require('modules.sidebar').generation")
  eval("require('modules.sidebar').git()")
  assert(eval("return require('modules.sidebar').generation") > gen, 'clicking Git should refresh')
  wait_for('Git sidebar after focusing Git', function()
    return eval([[
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local buf = vim.api.nvim_win_get_buf(win)
        if vim.bo[buf].filetype == 'git-changes'
          and table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n'):find('changed file.txt', 1, true) then
          return true
        end
      end
      return false
    ]])
  end)
  gen = eval("return require('modules.sidebar').generation")
  eval([[
    local win = require('modules.tabs').editor_win()
    if win then vim.api.nvim_set_current_win(win) end
  ]])
  eval([[
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'git-changes' then
        vim.api.nvim_set_current_win(win)
        return
      end
    end
    error('git list window missing')
  ]])
  wait_for('Git sidebar refresh after focusing from the editor', function()
    return eval("return require('modules.sidebar').generation") > gen
  end)
  wait_for('Git changes after focusing the git list', function()
    return eval([[
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local buf = vim.api.nvim_win_get_buf(win)
        if vim.bo[buf].filetype == 'git-changes'
          and table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n'):find('changed file.txt', 1, true) then
          return true
        end
      end
      return false
    ]])
  end)
  local function focus_git_list()
    if request('nvim_get_mode').mode == 'i' then
      request('nvim_input', '<Esc>')
      wait_for('leaving composer input before focusing Git list', function()
        return request('nvim_get_mode').mode == 'n'
      end)
    end
    eval([[
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'git-changes' then
          vim.api.nvim_set_current_win(win)
          return
        end
      end
      error('git list window missing')
    ]])
  end
  local function sidebar_text()
    focus_git_list()
    return eval("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')")
  end
  local function sidebar_line(label)
    focus_git_list()
    return eval(string.format(
      [[
      local label = %s
      local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
      for i, line in ipairs(lines) do
        if line:find(label, 1, true) and (not line:find('Staged', 1, true) or label:find('Staged', 1, true)) then
          return i
        end
      end
      return 0
    ]],
      string.format('%q', label)
    ))
  end
  local function focus_git_line(label)
    local line = sidebar_line(label)
    assert(line > 0, 'git line missing: ' .. label)
    eval('vim.api.nvim_win_set_cursor(0, { ' .. line .. ', 0 })')
    return line
  end
  local function log_text()
    return eval([[
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local buf = vim.api.nvim_win_get_buf(win)
        if vim.bo[buf].filetype == 'git-log' then
          return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
        end
      end
      return ''
    ]])
  end
  local function focus_log()
    eval([[
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'git-log' then
          vim.api.nvim_set_current_win(win)
          return
        end
      end
      error('git log window missing')
    ]])
  end
  local function log_line(label)
    focus_log()
    return eval(string.format(
      [[
      local label = %s
      local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
      for i, line in ipairs(lines) do
        if line:find(label, 1, true) then return i end
      end
      return 0
    ]],
      string.format('%q', label)
    ))
  end
  local function focus_log_line(label)
    local line = log_line(label)
    assert(line > 0, 'git log line missing: ' .. label)
    eval('vim.api.nvim_win_set_cursor(0, { ' .. line .. ', 0 })')
    return line
  end
  eval('vim.o.mousetime = 0') -- Sidebar cases below request individual clicks.
  local function click_sidebar(line, col)
    focus_git_list()
    local win = request('nvim_get_current_win')
    request('nvim_win_set_width', win, eval("return require('modules.sidebar').width()"))
    vim.wait(50)
    request('nvim_win_set_cursor', win, { line, 0 })
    eval([[vim.fn.winrestview({leftcol=0}); vim.cmd('normal! zz')]])
    request('nvim_command', 'redraw')
    local sp = eval(string.format('return vim.fn.screenpos(%d, %d, %d)', win, line, math.max(col, 1)))
    request('nvim_input_mouse', 'left', 'press', '', 0, sp.row - 1, sp.col - 1)
    request('nvim_input_mouse', 'left', 'release', '', 0, sp.row - 1, sp.col - 1)
    vim.wait(50)
  end
  local function right_click_sidebar(line, col)
    focus_git_list()
    local win = request('nvim_get_current_win')
    request('nvim_win_set_width', win, eval("return require('modules.sidebar').width()"))
    vim.wait(50)
    request('nvim_win_set_cursor', win, { line, 0 })
    eval([[vim.fn.winrestview({leftcol=0}); vim.cmd('normal! zz')]])
    request('nvim_command', 'redraw')
    local sp = eval(string.format('return vim.fn.screenpos(%d, %d, %d)', win, line, math.max(col, 1)))
    request('nvim_input_mouse', 'right', 'press', '', 0, sp.row - 1, sp.col - 1)
    request('nvim_input_mouse', 'right', 'release', '', 0, sp.row - 1, sp.col - 1)
  end
  for _, key in ipairs({ 'v', 'V', '<C-v>' }) do
    focus_git_list()
    request('nvim_input', key)
    vim.wait(80)
    assert(request('nvim_get_mode').mode == 'n', 'Git file list entered visual mode with ' .. key)
  end
  focus_git_list()
  eval("vim.cmd('normal! v')")
  wait_for('Git list exits visual mode entered outside mappings', function()
    return request('nvim_get_mode').mode == 'n'
  end)
  focus_log()
  for _, key in ipairs({ 'v', 'V', '<C-v>' }) do
    request('nvim_input', key)
    vim.wait(80)
    assert(request('nvim_get_mode').mode == 'n', 'Git commit log entered visual mode with ' .. key)
  end
  eval([[
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'git-composer' then
        vim.api.nvim_set_current_win(win)
        return
      end
    end
  ]])
  request('nvim_input', 'v')
  wait_for('visual mode still available in commit message', function()
    return request('nvim_get_mode').mode == 'v'
  end)
  request('nvim_input', 'v')
  wait_for('normal mode after commit-message selection', function()
    return request('nvim_get_mode').mode == 'n'
  end)
  focus_git_list()
  assert(
    sidebar_line('Staged Changes') > 0 and sidebar_line('deleted.txt') > 0 and sidebar_line('new.txt') > 0,
    'Git sections or changes missing'
  )
  right_click_sidebar(sidebar_line('changed file.txt'), 10)
  wait_for('Git right-click menu', function()
    return eval("return require('modules.context_menu').visible()")
  end)
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Stage file')]]),
    'unstaged Git menu should offer Stage file'
  )
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Add file to chat')]]),
    'Git file menu should offer Add file to chat'
  )
  request('nvim_input', '<CR>')
  wait_for('Git menu Check Diff action', function()
    return eval("return require('modules.diff').active()")
  end)
  eval("require('modules.sidebar').close_diff()")
  focus_git_line('changed file.txt')
  request('nvim_input', '<S-F10>')
  wait_for('keyboard context menu', function()
    return eval("return require('modules.context_menu').visible()")
  end)
  request('nvim_input', '<Esc>')
  wait_for('dismiss keyboard context menu', function()
    return eval("return not require('modules.context_menu').visible()")
  end)
  eval([[
    package.loaded['e2e-tree-api-before-menu'] = package.loaded['nvim-tree.api']
    package.loaded['nvim-tree.api'] = {
      fs = {
        rename = function() vim.g.context_tree_action = 'rename' end,
        remove = function() vim.g.context_tree_action = 'remove' end,
        create = function() vim.g.context_tree_action = 'create' end,
      },
      node = { open = { edit = function() vim.g.context_tree_action = 'toggle' end } },
      tree = {
        reload = function() vim.g.context_tree_action = 'refresh' end,
        get_node_under_cursor = function() return { type = 'file', absolute_path = vim.env.E2E_DIR .. '/repo/app.ts' } end,
      },
    }
    require('modules.context_menu').tree({ type = 'file', absolute_path = vim.env.E2E_DIR .. '/repo/app.ts' })
  ]])
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Rename')]]),
    'file tree menu should offer Rename'
  )
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Add file to chat')]]),
    'file tree menu should offer Add file to chat'
  )
  eval([[
    local labels = require('modules.context_menu').labels()
    for i, label in ipairs(labels) do
      if label == 'Rename' then
        require('modules.context_menu').select(i)
        return
      end
    end
    error('Rename missing from file tree menu')
  ]])
  wait_for('tree menu rename action', function()
    return eval('return vim.g.context_tree_action') == 'rename'
  end)
  eval([[require('modules.context_menu').tree({ type = 'directory', absolute_path = vim.env.E2E_DIR .. '/repo' })]])
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Expand / collapse')]]),
    'folder menu should offer expand/collapse'
  )
  eval([[require('modules.context_menu').select(1)]])
  wait_for('folder menu action', function()
    return eval('return vim.g.context_tree_action') == 'toggle'
  end)
  eval([[
    vim.cmd('topleft vsplit')
    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_win_set_buf(win, buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'app.ts' })
    vim.bo[buf].filetype = 'NvimTree'
    require('modules.sidebar').tree_setup().on_attach(buf)
    vim.api.nvim_exec_autocmds('BufWinEnter', { buffer = buf })
    vim.g.e2e_tree_win = win
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'app.ts' })
  ]])
  wait_for('Files top spacing after tree redraw', function()
    return eval([[
      local buf = vim.api.nvim_win_get_buf(vim.g.e2e_tree_win)
      local marks = vim.api.nvim_buf_get_extmarks(buf, vim.api.nvim_get_namespaces().SidebarTreeSpacing, 0, -1,
        { details = true })
      if #marks ~= 1 or marks[1][2] ~= 0 or marks[1][4].virt_lines_above ~= true then
        return false
      end
      vim.cmd('redraw')
      local sp = vim.fn.screenpos(vim.g.e2e_tree_win, 1, 1)
      local top = vim.api.nvim_win_get_position(vim.g.e2e_tree_win)[1]
      return sp.row >= top + 3
    ]])
  end)
  local tree_pos = eval([[return vim.fn.screenpos(vim.g.e2e_tree_win, 1, 1)]])
  local tree_top = request('nvim_win_get_position', eval('return vim.g.e2e_tree_win'))[1]
  assert(
    tree_pos.row >= tree_top + 3,
    'Files tree should show a blank row beneath its tab: row=' .. tree_pos.row .. ' top=' .. tree_top
  )
  request('nvim_input_mouse', 'right', 'press', '', 0, tree_pos.row, tree_pos.col - 1)
  request('nvim_input_mouse', 'right', 'release', '', 0, tree_pos.row, tree_pos.col - 1)
  wait_for('file tree right-click menu', function()
    return eval("return require('modules.context_menu').visible()")
  end)
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Open file')]]),
    'tree right-click menu missing Open file'
  )
  eval("require('modules.context_menu').close(true)")
  eval([[vim.api.nvim_win_close(vim.g.e2e_tree_win, true)]])
  eval("package.loaded['nvim-tree.api'] = package.loaded['e2e-tree-api-before-menu']")
  eval("require('modules.sidebar').git()")
  wait_for('Git list after tree context test', function()
    return sidebar_text():find('changed file.txt', 1, true) ~= nil
  end)
  eval([[
    local win = require('modules.tabs').editor_win()
    _G.EditorTabClick(vim.api.nvim_win_get_buf(win), 0, 'r')
  ]])
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Close other editor tabs')]]),
    'editor tab menu should offer tab actions'
  )
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Add file to chat')]]),
    'editor tab menu should offer Add file to chat'
  )
  eval("require('modules.context_menu').close(true)")
  eval([[
    local id = vim.tbl_keys(require('modules.agents').sessions)[1]
    _G.ChatTabClick(id, 0, 'r')
  ]])
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Close chat')]]),
    'chat tab menu should offer Close chat'
  )
  eval("require('modules.context_menu').close(true)")
  eval("_G.SidebarFiles(0, 0, 'r')")
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Open files')]]),
    'sidebar tab menu should offer its view'
  )
  eval("require('modules.context_menu').close(true)")
  wait_for('commit graph', function()
    local text = log_text()
    return log_line('COMMITS') > 0 and text:find('initial', 1, true) ~= nil
  end)
  local shown = sidebar_text()
  assert(
    shown:sub(1, 1) == '\n' and not shown:find('SOURCE CONTROL', 1, true),
    'Git list should not repeat the tab title'
  )
  local function tree_icons_safe()
    return eval([[
      local function folder_ok(icons)
        -- nvim-tree/node/directory.lua:210 indexes web_devicons.folder.enable
        return icons.show.file == true and icons.show.folder == true
          and icons.show.folder_arrow == true
          and type(icons.padding) == 'table'
          and icons.padding.icon == ' '
          and icons.web_devicons.file.enable == true
          and icons.web_devicons.file.color == true
          and icons.web_devicons.folder.enable == false
          and icons.web_devicons.folder.color == false
          and icons.glyphs.folder.arrow_closed == '>'
          and icons.glyphs.folder.arrow_open == 'v'
          and type(icons.glyphs.folder.default) == 'string'
          and type(icons.glyphs.folder.open) == 'string'
      end
      local icons = require('modules.icons')
      if not folder_ok(icons.tree_icons()) then return false end
      local live = package.loaded['nvim-tree.config']
      local drawn = live and live.g and live.g.renderer and live.g.renderer.icons
      return drawn and type(drawn.web_devicons.folder.enable) == 'boolean'
    ]])
  end
  assert(tree_icons_safe(), 'Files sidebar should show colored file type icons')
  assert(
    eval("return require('modules.sidebar').tree_setup().renderer.highlight_git") == 'name',
    'Files tree should color names from git status, not icons'
  )
  assert(
    eval([[
      local label = require('modules.sidebar').tree_setup().renderer.root_folder_label
      return type(label) == 'function'
        and label('/tmp/work/nvim.setup') == 'nvim.setup'
        and label('/tmp/work/nvim.setup/..') ~= '/tmp/work/nvim.setup/..'
    ]]),
    'Files tree should show only the project folder name on the first line'
  )
  assert(
    eval("return require('modules.sidebar').tree_setup().renderer.highlight_opened_files") == 'none',
    'opened files should not get a non-git color'
  )
  assert(
    eval([[
    local function hex(hl)
      local fg = hl.fg or hl.ctermfg
      return fg and string.format('#%06x', fg) or nil
    end
    local normal = vim.api.nvim_get_hl(0, { name = 'Normal', link = false })
    local special = vim.api.nvim_get_hl(0, { name = 'NvimTreeSpecialFile', link = false })
    local ignored = vim.api.nvim_get_hl(0, { name = 'NvimTreeGitFileIgnoredHL', link = false })
    local ignored_folder = vim.api.nvim_get_hl(0, { name = 'NvimTreeGitFolderIgnoredHL', link = false })
    local dirty = vim.api.nvim_get_hl(0, { name = 'NvimTreeGitFileDirtyHL', link = false })
    return hex(special) == hex(normal)
      and hex(ignored) == hex(normal)
      and hex(ignored_folder) == '#665c54'
      and not special.underline
      and hex(dirty) == '#d79921'
  ]]),
    'unmodified Files entries should be Normal; git dirty should be faded yellow; ignored folders should be dim'
  )
  assert(
    eval([[
    local found_icon, found_git = false, false
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.bo[buf].filetype == 'git-changes' then
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
          local hl = mark[4] and mark[4].hl_group
          if type(hl) == 'string' and hl:find('DevIcon', 1, true) then found_icon = true end
          if type(hl) == 'string' and hl:find('GitChange', 1, true) then found_git = true end
        end
      end
    end
    return found_icon and found_git
  ]]),
    'Git sidebar should color icons by file type and names by git status'
  )
  assert(
    eval([[
    for _, range in ipairs(vim.fn.getcellwidths()) do
      if range[1] <= 0xF07B and range[2] >= 0xF07B and range[3] == 2 then return false end
    end
    return true
  ]]),
    'Devicons should occupy one cell so they do not overlap filenames'
  )
  assert(
    shown:find('T changed file.txt', 1, true)
      and shown:find('T deleted.txt', 1, true)
      and shown:find('T new.txt', 1, true),
    'txt icon missing in Git'
  )
  assert(shown:find('S app.ts', 1, true) and shown:find('R lib.rs', 1, true), 'extension icons missing in Git')
  assert(
    not shown:find('S lib.rs', 1, true) and not shown:find('R app.ts', 1, true),
    'Git file icons should follow the extension'
  )
  assert(not shown:find('Click', 1, true), 'mouse hint should not be shown')
  assert(shown:find('[Commit]', 1, true) and shown:find('Ctrl+Enter', 1, true), 'commit button missing')
  assert(shown:find('[Check Diff]', 1, true), 'Check Diff button missing')
  assert(shown:find('[Push]', 1, true), 'Push button missing: ' .. shown)
  assert(shown:find('x revert', 1, true) and shown:find('i message', 1, true), 'keyboard helper text missing')
  assert(shown:find('[Stage All]', 1, true) and shown:find('[Revert All]', 1, true), 'bulk change actions missing')
  assert(
    eval([[
    local found = false
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'git-composer' then
        local buf = vim.api.nvim_win_get_buf(win)
        local marks = vim.api.nvim_buf_get_extmarks(buf, vim.api.nvim_get_namespaces().GitComposer, 0, -1,
          { details = true })
        local spaced = false
        for _, mark in ipairs(marks) do
          if mark[2] == 0 and mark[4].virt_lines_above then spaced = true end
        end
        local pos = vim.fn.screenpos(win, 1, 1)
        local top = vim.api.nvim_win_get_position(win)[1]
        found = spaced and pos.row >= top + 3
          and vim.api.nvim_win_call(win, function() return vim.opt_local.fillchars:get().eob == ' ' end)
      end
    end
    return found
  ]]),
    'commit message composer should have top spacing and hide end-of-buffer markers'
  )
  assert(
    eval([[
    local marks = vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_get_namespaces().GitChanges, 0, -1, { details = true })
    local seen = {}
    for _, mark in ipairs(marks) do seen[mark[4].hl_group] = true end
    return seen.GitChangeDeleted and seen.GitChangeModified and seen.GitChangeAdded
  ]]),
    'change colors missing'
  )
  local function diff_text()
    return eval([[local buf = require('modules.diff').buffer()
      return buf and table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n') or '' ]])
  end
  local windows_before_diff = eval('return #vim.api.nvim_tabpage_list_wins(0)')
  local previous_editor_buf = eval("return vim.api.nvim_win_get_buf(require('modules.tabs').editor_win())")
  click_sidebar(sidebar_line('[Check Diff]'), 6)
  wait_for('diff button to open in editor', function()
    return diff_text():find('Unstaged diff:', 1, true) and diff_text():find('%+after')
  end)
  assert(
    eval([[local tabs = require('modules.tabs')
    return vim.api.nvim_win_get_buf(tabs.editor_win()) == require('modules.diff').buffer()]]),
    'diff must open in editor pane'
  )
  assert(eval('return #vim.api.nvim_tabpage_list_wins(0)') == windows_before_diff, 'diff must not create a split')
  click_sidebar(sidebar_line('deleted.txt'), 10)
  wait_for('deleted file diff from sidebar click', function()
    return diff_text():find('deleted.txt', 1, true) and diff_text():find('%-before')
  end)
  vim.wait(500)
  click_sidebar(sidebar_line('app.ts'), 10)
  wait_for('untracked file diff from sidebar click', function()
    return diff_text():find('app.ts', 1, true) and diff_text():find('%+export')
  end)
  local close_line = sidebar_line('[Close Diff]')
  assert(close_line > 0, 'Close Diff button missing')
  click_sidebar(close_line, 6)
  wait_for('closing diff restores editor tab', function()
    return eval("return not require('modules.diff').active()")
  end)
  assert(
    eval("return vim.api.nvim_win_get_buf(require('modules.tabs').editor_win())") == previous_editor_buf,
    'Close Diff should restore previous editor tab'
  )
  focus_git_line('changed file.txt')
  request('nvim_input', 'd')
  wait_for('d opens selected file diff', function()
    return diff_text():find('changed file.txt', 1, true) and diff_text():find('%+after')
  end)
  eval("vim.api.nvim_set_current_win(require('modules.tabs').editor_win())")
  request('nvim_input', '<C-w>')
  wait_for('Ctrl-W closes diff tab', function()
    return eval("return not require('modules.diff').active()")
  end)
  click_sidebar(sidebar_line('Changes  ('), 2)
  wait_for('collapsing changes with mouse', function()
    return sidebar_line('changed file.txt') == 0
  end)
  vim.wait(500)
  click_sidebar(sidebar_line('Changes  ('), 2)
  wait_for('expanding changes with mouse', function()
    return sidebar_line('changed file.txt') > 0
  end)
  focus_git_line('changed file.txt')
  eval([[
    local original = vim.system
    package.loaded['e2e-git-system'] = original
    vim.g.e2e_git_status_delayed = false
    vim.system = function(args, opts, callback)
      if args[4] == 'status' and not vim.g.e2e_git_status_delayed then
        vim.g.e2e_git_status_delayed = true
        return original(args, opts, function(result)
          vim.defer_fn(function() callback(result) end, 400)
        end)
      end
      return original(args, opts, callback)
    end
    require('modules.sidebar').refresh()
  ]])
  wait_for('delayed Git status refresh', function()
    return eval('return vim.g.e2e_git_status_delayed') == true
  end)
  assert(sidebar_text():find('changed file.txt', 1, true), 'Git refresh must keep the clickable file list visible')
  click_sidebar(sidebar_line('changed file.txt'), 2)
  eval("vim.system = package.loaded['e2e-git-system']")
  wait_for('staging from Git sidebar', function()
    local result = vim
      .system({ 'git', '-C', vim.env.E2E_DIR .. '/repo', 'diff', '--cached', '--name-only' }, { text = true })
      :wait()
    return result.stdout:find('changed file.txt', 1, true) ~= nil
  end)
  assert(
    eval('return vim.bo.filetype') == 'git-changes' and request('nvim_get_mode').mode == 'n',
    'single Git click during refresh should keep focus and normal mode in the file list'
  )
  wait_for('Git sidebar refresh', function()
    return sidebar_text():find('M  T changed file.txt', 1, true) ~= nil
  end)
  wait_for('Unstage All action', function()
    return sidebar_line('[Unstage All]') > 0
  end)
  vim.wait(500)
  click_sidebar(sidebar_line('changed file.txt'), 2)
  wait_for('unstaging with mouse', function()
    local result = vim
      .system({ 'git', '-C', vim.env.E2E_DIR .. '/repo', 'diff', '--cached', '--name-only' }, { text = true })
      :wait()
    return not result.stdout:find('changed file.txt', 1, true)
  end)
  wait_for('unstaged section refresh', function()
    return sidebar_text():find('+  M  T changed file.txt', 1, true) ~= nil
  end)
  focus_git_line('changed file.txt')
  request('nvim_input', 's')
  wait_for('keyboard staging', function()
    local result = vim
      .system({ 'git', '-C', vim.env.E2E_DIR .. '/repo', 'diff', '--cached', '--name-only' }, { text = true })
      :wait()
    return result.stdout:find('changed file.txt', 1, true) ~= nil
  end)
  wait_for('staged file after keyboard', function()
    return sidebar_text():find('M  T changed file.txt', 1, true) ~= nil and sidebar_line('[Unstage All]') > 0
  end)
  focus_git_list()
  request('nvim_input', 'U')
  wait_for('unstage all', function()
    local result = vim
      .system({ 'git', '-C', vim.env.E2E_DIR .. '/repo', 'diff', '--cached', '--name-only' }, { text = true })
      :wait()
    return result.stdout:find('changed file.txt', 1, true) == nil
  end)
  wait_for('changes restored after unstage all', function()
    return sidebar_text():find('+  M  T changed file.txt', 1, true) ~= nil
  end)
  focus_git_line('new.txt')
  request('nvim_input', 's')
  wait_for('staging new file for commit', function()
    local result = vim
      .system({ 'git', '-C', vim.env.E2E_DIR .. '/repo', 'diff', '--cached', '--name-only' }, { text = true })
      :wait()
    return result.stdout:find('new.txt', 1, true) ~= nil
  end)
  wait_for('staged new file in sidebar', function()
    return sidebar_line('[Unstage All]') > 0 and sidebar_text():find('new.txt', 1, true) ~= nil
  end)
  right_click_sidebar(sidebar_line('new.txt'), 10)
  wait_for('staged Git context menu', function()
    return eval("return require('modules.context_menu').visible()")
  end)
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Unstage file')]]),
    'staged Git menu should offer Unstage file'
  )
  request('nvim_input', '<Esc>')
  focus_git_line('new.txt')
  request('nvim_input', 'd')
  wait_for('staged new file diff', function()
    return diff_text():find('Staged diff: new.txt', 1, true) and diff_text():find('%+new')
  end)
  eval("require('modules.sidebar').close_diff()")
  eval([[
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.bo[buf].filetype == 'git-composer' then
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'e2e commit from sidebar' })
      end
    end
  ]])
  focus_git_list()
  vim.wait(100)
  wait_for('Git list ready after diff close', function()
    return sidebar_text():find('[Commit]', 1, true) ~= nil
  end)
  request('nvim_input', 'C')
  wait_for('commit from Git sidebar', function()
    local result = vim
      .system({ 'git', '-C', vim.env.E2E_DIR .. '/repo', 'log', '-1', '--pretty=%s' }, { text = true })
      :wait()
    return (result.stdout or ''):find('e2e commit from sidebar', 1, true) ~= nil
  end)
  wait_for('committed file leaving changes', function()
    local text = sidebar_text()
    return not text:find('Loading', 1, true) and sidebar_line('new.txt') == 0 and sidebar_line('changed file.txt') > 0
  end)
  wait_for('commit graph after sidebar commit', function()
    return log_text():find('e2e commit from sidebar', 1, true) ~= nil
  end)
  focus_log_line('e2e commit from sidebar')
  eval("require('modules.sidebar').context_menu('log')")
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Copy commit hash')]]),
    'commit log menu should offer hash action'
  )
  request('nvim_input', '<Esc>')
  local function in_mid_editor()
    return eval([[
      local tabs = require('modules.tabs')
      local win = vim.api.nvim_get_current_win()
      local ft = vim.bo[vim.api.nvim_win_get_buf(win)].filetype
      return win == tabs.editor_win()
        and win ~= require('modules.agents').win
        and ft ~= 'git-changes' and ft ~= 'git-log' and ft ~= 'git-composer' and ft ~= 'NvimTree' and ft ~= 'setup-settings' and ft ~= 'setup-themes'
    ]])
  end
  local function has_editor_tab()
    return eval([[
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if require('modules.tabs').editor_buf(buf) then return true end
      end
      return false
    ]])
  end
  local wins_before_open = eval('return #vim.api.nvim_tabpage_list_wins(0)')
  focus_git_line('changed file.txt')
  request('nvim_input', '<CR>')
  wait_for('opening changed file', function()
    return eval("return vim.api.nvim_buf_get_name(0):find('changed file.txt', 1, true) ~= nil")
  end)
  assert(in_mid_editor(), 'git file should open in the mid editor')
  assert(
    eval('return #vim.api.nvim_tabpage_list_wins(0)') == wins_before_open,
    'git file should reuse the mid editor, not split'
  )
  eval("require('modules.sidebar').git()")
  wait_for('Git sidebar after opening a file', function()
    return sidebar_line('changed file.txt') > 0 and log_text():find('e2e commit from sidebar', 1, true) ~= nil
  end)
  focus_log_line('e2e commit from sidebar')
  request('nvim_input', '<CR>')
  wait_for('opening a commit from the graph', function()
    return eval([[
      return vim.bo.filetype == 'git'
        and table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find('e2e commit from sidebar', 1, true) ~= nil
    ]])
  end)
  assert(in_mid_editor(), 'git commit should open in the mid editor')
  eval("require('modules.sidebar').git()")
  wait_for('Git sidebar after showing a commit', function()
    return sidebar_line('changed file.txt') > 0
  end)
  focus_git_line('changed file.txt')
  request('nvim_input', '<CR>')
  wait_for('opening a file after a commit view', function()
    return eval("return vim.api.nvim_buf_get_name(0):find('changed file.txt', 1, true) ~= nil")
  end)
  assert(in_mid_editor(), 'git file after a commit view should open in the mid editor')
  eval('vim.cmd("quit")')
  wait_for('keeping the editor pane after :q', function()
    return eval("return require('modules.tabs').editor_win() ~= nil") and has_editor_tab()
  end)
  eval([[
    local tabs = require('modules.tabs')
    local win = tabs.ensure()
    local scratch = vim.api.nvim_create_buf(false, true)
    if win then vim.api.nvim_win_set_buf(win, scratch) end
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if tabs.editor_buf(buf) then
        vim.bo[buf].modified = false
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
  ]])
  wait_for('no editor tabs remaining', function()
    return not has_editor_tab()
  end)
  eval("require('modules.sidebar').git()")
  wait_for('Git sidebar after closing editor tabs', function()
    return sidebar_line('changed file.txt') > 0
  end)
  focus_git_line('changed file.txt')
  request('nvim_input', '<CR>')
  wait_for('opening a file when no tabs remain', function()
    return eval("return vim.api.nvim_buf_get_name(0):find('changed file.txt', 1, true) ~= nil")
  end)
  assert(in_mid_editor(), 'git file should open in a new mid-editor tab')
  assert(has_editor_tab(), 'opening from git should add a tab when none remain')
  eval("require('modules.sidebar').git()")
  wait_for('Git sidebar after opening a file with no tabs', function()
    return sidebar_line('changed file.txt') > 0
  end)
  request('nvim_input', 'i')
  wait_for('keyboard focus on commit message', function()
    return eval("return vim.bo[vim.api.nvim_get_current_buf()].filetype == 'git-composer'")
      and request('nvim_get_mode').mode == 'i'
  end)
  request('nvim_input', '<Esc>')
  wait_for('leaving commit message insert', function()
    local mode = request('nvim_get_mode').mode
    return mode ~= 'i' and mode ~= 't'
  end)
  eval('vim.fn.confirm = function() return 1 end')
  focus_git_line('changed file.txt')
  request('nvim_input', 'x')
  wait_for('reverting a changed file', function()
    local f = io.open(vim.env.E2E_DIR .. '/repo/changed file.txt', 'r')
    if not f then
      return false
    end
    local text = f:read('*a')
    f:close()
    return text == 'before\n'
  end)
  wait_for('reverted file leaving changes', function()
    local text = sidebar_text()
    return not text:find('Loading', 1, true)
      and sidebar_line('changed file.txt') == 0
      and sidebar_line('deleted.txt') > 0
  end)
  eval("require('modules.sidebar').files()")
  eval("require('modules.tabs').focus()")
  print('PASS: asynchronous Git sidebar, switching, staging and opening files')

  assert(eval("return vim.fn.exists(':IconTheme')") == 0, 'icon pack picker should be removed')
  assert(eval("return vim.fn.maparg('<C-S-i>', 'n')") == '', 'Ctrl+Shift+I should not switch icon packs')
  assert(eval("return require('modules.icons').file_icon('app.ts')") == 'S', 'Devicons should mark .ts files')
  assert(eval("return require('modules.icons').file_icon('lib.rs')") == 'R', 'Devicons should mark .rs files')
  assert(
    eval("local _, hl = require('modules.icons').file_icon('app.ts'); return hl") == 'DevIconTest',
    'Devicons should return a type color group'
  )
  assert(eval("return require('modules.icons').tree_icons().web_devicons.file.enable") == true)
  assert(
    eval("return require('modules.icons').tree_icons().web_devicons.file.color") == true,
    'Files icons should keep file-type colors'
  )
  assert(
    eval("return require('modules.icons').tree_icons().web_devicons.folder.enable") == false,
    'folders must not use file Devicons'
  )
  assert(tree_icons_safe(), 'Files sidebar should keep nvim-tree folder icons')
  assert(eval("return require('modules.icons').tree_icons().show.folder_arrow") == true)
  assert(eval("return require('modules.icons').tree_icons().glyphs.folder.arrow_closed") == '>')
  print('PASS: Devicons only, one-cell Nerd Font glyphs')

  eval("require('modules.sidebar').settings()")
  wait_for('Settings sidebar', function()
    return eval('return vim.bo.filetype') == 'setup-settings'
  end)
  local settings_text = eval("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')")
  assert(
    settings_text:sub(1, 1) == '\n' and not settings_text:find('SETTINGS', 1, true),
    'Settings should begin with a blank line instead of a repeated heading'
  )
  assert(
    settings_text:find('File icons', 1, true) and settings_text:find('[Reload config]', 1, true),
    'Settings panel missing controls: ' .. settings_text
  )
  assert(
    settings_text:find('Color theme: Gruvbox Dark', 1, true),
    'Settings should show the current color theme: ' .. settings_text
  )
  assert(settings_text:find('Indent width', 1, true), 'Settings should expose editing defaults')
  assert(
    eval("return require('modules.settings').get().scrollbars") == nil and not settings_text:find('Scrollbars', 1, true),
    'Settings should not expose removed Scrollbars option'
  )
  eval([[for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find('File icons', 1, true) then vim.api.nvim_win_set_cursor(0, {i, 0}); break end
  end]])
  request('nvim_input', '<CR>')
  wait_for('icons off from Settings', function()
    return eval("return require('modules.settings').get().icons") == false
      and eval("return require('modules.icons').file_icon('app.ts')") == ' '
      and eval("return require('modules.icons').agent_icon('codex')") == ' '
      and eval("return require('modules.icons').agent_glyph('codex')") ~= ' '
  end)
  assert(
    eval("return require('modules.icons').tree_icons().web_devicons.file.enable") == false,
    'Files tree should hide Devicons when icons are off'
  )
  assert(eval('return vim.o.background') == 'dark', 'Settings must keep a dark background')
  local saved = eval([[
    local path = require('modules.settings').file()
    return table.concat(vim.fn.readfile(path), '\n')
  ]])
  assert(
    saved:find('"theme":"gruvbox"', 1, true) or saved:find('"theme": "gruvbox"', 1, true),
    'settings.json should persist the catalog theme'
  )
  assert(
    saved:find('"icons":false', 1, true) or saved:find('"icons": false', 1, true),
    'settings.json should persist icons'
  )
  eval([[
    local path = require('modules.settings').file()
    vim.fn.writefile({ '{"theme":"light","icons":true}' }, path)
  ]])
  eval([[for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find('[Reload config]', 1, true) then vim.api.nvim_win_set_cursor(0, {i, 0}); break end
  end]])
  request('nvim_input', '<CR>')
  wait_for('reload settings from disk', function()
    return eval("return require('modules.settings').get().icons") == true
      and eval("return require('modules.icons').file_icon('app.ts')") == 'S'
      and eval("return require('modules.settings').get().theme") == 'gruvbox'
  end)
  assert(eval('return vim.o.background') == 'dark', 'Reload must ignore an unknown theme in settings.json')
  request('nvim_input', 'q')
  wait_for('return to Files from Settings', function()
    return eval("return require('modules.sidebar').view") == 'files'
  end)
  assert(eval("return vim.fn.exists(':SetupSettings')") == 2, ':SetupSettings should open the Settings tab')
  assert(eval("return vim.fn.maparg('<C-,>', 'n')") ~= '', 'Ctrl+, should open Settings')
  assert(eval("return vim.fn.maparg('<leader>p', 'n')") ~= '', 'Command palette should have a terminal-safe shortcut')
  assert(eval("return vim.fn.exists(':CommandPalette')") == 2, 'Command palette command missing')
  assert(eval("return require('modules.settings').set('indent', 4)") == true, 'Indent setting should save')
  assert(eval('return vim.o.shiftwidth') == 4, 'Indent setting should apply immediately')
  assert(eval("return require('modules.settings').reset('indent')") == true, 'Indent setting should reset')
  assert(eval('return vim.o.shiftwidth') == 2, 'Indent default should be restored')
  eval("require('modules.sidebar').settings()")
  wait_for('Settings before Color theme', function()
    return eval('return vim.bo.filetype') == 'setup-settings'
  end)
  eval([[for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find('Color theme', 1, true) then vim.api.nvim_win_set_cursor(0, {i, 0}); break end
  end]])
  request('nvim_input', '<CR>')
  wait_for('Themes sidebar from Settings', function()
    return eval('return vim.bo.filetype') == 'setup-themes'
      and eval("return require('modules.sidebar').view") == 'themes'
  end)
  local themes_text = eval("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')")
  assert(themes_text:sub(1, 1) == '\n', 'Themes should begin with a blank line')
  assert(themes_text:find('Search themes', 1, true), 'Themes should show a search field: ' .. themes_text)
  assert(
    themes_text:find('Cursor Dark', 1, true) and themes_text:find('VS Code Dark+', 1, true),
    'Familiar themes should be listed: ' .. themes_text
  )
  assert(eval('return #require("modules.themes").list()') == 20, 'Catalog must stay at 20 themes')
  assert(
    eval([[return require('modules.themes').search('cursor')[1].id == 'cursor-dark']]),
    'Search cursor should hit Cursor Dark first'
  )
  assert(
    eval([[return require('modules.themes').search('tokyo')[1].id == 'tokyonight']]),
    'Search tokyo should hit Tokyo Night'
  )
  eval("require('modules.themes').search_query = nil")
  eval([[for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find('Tokyo Night', 1, true) and not line:find('Storm', 1, true) then
      vim.api.nvim_win_set_cursor(0, {i, 0}); break
    end
  end]])
  request('nvim_input', '<CR>')
  wait_for('Tokyo Night applied', function()
    return eval("return require('modules.settings').get().theme") == 'tokyonight'
      and eval('return vim.g.colors_name') == 'tokyonight-night'
  end)
  local tokyo_tab = eval("return vim.api.nvim_get_hl(0, { name = 'PaneTabActive', link = false })")
  local function hl_hex_theme(hl)
    local bg = hl.bg or hl.ctermbg
    assert(bg, 'active tab needs a fill after a theme change')
    return string.format('#%06x', bg)
  end
  assert(
    hl_hex_theme(tokyo_tab) == '#7aa2f7',
    'Tokyo Night chrome should color the active tab, got ' .. hl_hex_theme(tokyo_tab)
  )
  assert(
    eval([[
    local a = require('modules.appearance')
    local function color(hex) return tonumber(hex:sub(2), 16) end
    local bar = vim.api.nvim_get_hl(0, { name = 'StatusLine', link = false })
    local right = vim.api.nvim_get_hl(0, { name = 'SLRight', link = false })
    local point = vim.api.nvim_get_hl(0, { name = 'SLRightSep', link = false })
    local mode = vim.api.nvim_get_hl(0, { name = 'SLModeNormal', link = false })
    local mode_point = vim.api.nvim_get_hl(0, { name = 'SLModeNormalSep', link = false })
    return bar.bg == color(a.bar_fill) and right.fg == color(a.tab_ink)
      and right.bg == color(a.tab_accent) and point.fg == right.bg and point.bg == bar.bg
      and mode.bg == color(a.modes.Normal) and mode_point.fg == mode.bg and mode_point.bg == bar.bg
  ]]),
    'switching themes must recolor both statusline segments and their connecting points'
  )
  assert(
    eval([[
      local a = require('modules.appearance')
      local term = vim.api.nvim_get_hl(0, { name = 'Terminal', link = false })
      return vim.g.terminal_color_0 == '#000000'
        and vim.g.terminal_color_7 == '#e5e5e5'
        and a.theme_ansi()[11] == '#7aa2f7'
        and not term.bg
        and term.fg == tonumber('c0caf5', 16)
    ]]),
    'switching theme must recolor agent ANSI without painting a Terminal fill'
  )
  assert(eval("return require('modules.themes').select('gruvbox')") == true)
  wait_for('reset theme helper', function()
    return eval("return require('modules.settings').get().theme") == 'gruvbox'
  end)
  eval("require('modules.sidebar').settings()")
  wait_for('Settings to reset theme', function()
    return eval('return vim.bo.filetype') == 'setup-settings'
  end)
  eval([[for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find('Color theme', 1, true) then vim.api.nvim_win_set_cursor(0, {i, 0}); break end
  end]])
  request('nvim_input', 'x')
  wait_for('Color theme reset', function()
    return eval("return require('modules.settings').get().theme") == 'gruvbox'
  end)
  assert(eval("return vim.fn.exists(':SetupThemes')") == 2, ':SetupThemes should open the Themes tab')
  eval("require('modules.sidebar').themes()")
  wait_for('Themes command', function()
    return eval('return vim.bo.filetype') == 'setup-themes'
  end)
  request('nvim_input', '/cursor<CR>')
  wait_for('theme search filter', function()
    return eval([[
      local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
      return text:find('Cursor Dark', 1, true) and not text:find('Gruvbox Dark', 1, true)
    ]])
  end)
  request('nvim_input', 'q')
  wait_for('return to Files from Themes', function()
    return eval("return require('modules.sidebar').view") == 'files'
  end)
  eval("require('modules.sidebar').extensions()")
  wait_for('Extensions sidebar', function()
    return eval('return vim.bo.filetype') == 'setup-extensions'
  end)
  assert(
    eval([[
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    return lines[1] == '' and not table.concat(lines, '\n'):find('EXTENSIONS', 1, true)
  ]]),
    'Extensions should begin with a blank line instead of a repeated heading'
  )
  eval([[
    local installed = false
    local callbacks = {}
    local pkg = {
      is_installed = function() return installed end,
      is_installing = function() return false end,
      is_uninstalling = function() return false end,
      once = function(_, event, callback) callbacks[event] = callback end,
      install = function() installed = true; callbacks['install:success']() end,
      uninstall = function() installed = false; callbacks['uninstall:success']() end,
    }
    package.loaded['mason-registry'] = {
      get_installed_package_names = function() return installed and { 'test-tool' } or {} end,
      get_all_package_names = function() return { 'test-tool', 'other-tool' } end,
      get_package = function(name) assert(name == 'test-tool'); return pkg end,
      is_installed = function(name) return name == 'test-tool' and installed end,
    }
    require('modules.extensions').search_mason('test')
  ]])
  assert(
    eval([[return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find('MARKETPLACE', 1, true) ~= nil]]),
    'Extensions should show marketplace heading'
  )
  assert(
    eval([[return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find('> test', 1, true) ~= nil]]),
    'Extensions should show search query in sidebar'
  )
  assert(
    eval([[return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find('test-tool', 1, true) ~= nil]]),
    'Mason search should list package'
  )
  eval([[for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find('test-tool', 1, true) and line:find('◆', 1, true) then vim.api.nvim_win_set_cursor(0, {i, 0}); break end
  end]])
  request('nvim_input', '<CR>')
  wait_for('Mason package install from Extensions row', function()
    return eval(
      [[return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find('[Installed]', 1, true) ~= nil]]
    )
  end)
  request('nvim_input', '/<BS><BS><BS><BS>other<CR>')
  wait_for('inline Mason search', function()
    return eval([[local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
      return lines[3] == '  > other' and table.concat(lines, '\n'):find('other-tool', 1, true) ~= nil]])
  end)
  eval("package.loaded['mason-registry'] = nil")
  assert(eval("return require('modules.extensions').add('../unsafe')") == false, 'Reject unsafe plugin IDs')
  assert(
    eval(
      [[return #require('modules.extensions').parse_search('{"items":[{"full_name":"folke/todo-comments.nvim","description":"TODO tools"},{"full_name":"../unsafe"}]}')]]
    ) == 1,
    'Search results must reject unsafe repositories'
  )
  assert(eval("return require('modules.extensions').add('folke/todo-comments.nvim')") == true, 'Add user plugin')
  assert(
    eval("return require('modules.extensions').specs()[1][1]") == 'folke/todo-comments.nvim',
    'Plugin manifest should load'
  )
  assert(eval("return require('modules.extensions').remove('folke/todo-comments.nvim')") == true, 'Remove user plugin')
  local reload_win = request('nvim_get_current_win')
  local reload_buf = request('nvim_get_current_buf')
  local reload_tab = request('nvim_get_current_tabpage')
  local reload_windows = eval('return #vim.api.nvim_tabpage_list_wins(0)')
  local reload_pos = eval([[
    package.loaded['e2e-original-restart'] = vim.cmd.restart
    vim.g.e2e_restart_opts = nil
    vim.cmd.restart = function(opts) vim.g.e2e_restart_opts = opts end
    for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      if line:find('[Reload Neovim]', 1, true) then
        vim.api.nvim_win_set_cursor(0, { i, 0 })
        return vim.fn.screenpos(vim.api.nvim_get_current_win(), i, 3)
      end
    end
    error('Reload Neovim action missing')
  ]])
  assert(reload_pos.row > 0 and reload_pos.col > 0, 'Reload Neovim button must be visible for a click')
  request('nvim_input_mouse', 'left', 'press', '', 0, reload_pos.row - 1, reload_pos.col - 1)
  request('nvim_input_mouse', 'left', 'release', '', 0, reload_pos.row - 1, reload_pos.col - 1)
  wait_for('Reload Neovim click', function()
    return eval('return vim.g.e2e_restart_opts ~= nil')
  end)
  assert(
    eval([[
    local opts = vim.g.e2e_restart_opts
    vim.cmd.restart = package.loaded['e2e-original-restart']
    return opts.bang == true and opts.args[1] == '+qall!'
  ]]),
    'Reload Neovim must skip native window restore and use the saved project session'
  )
  assert(
    request('nvim_get_current_win') == reload_win
      and request('nvim_get_current_buf') == reload_buf
      and request('nvim_get_current_tabpage') == reload_tab
      and request('nvim_get_mode').mode == 'n'
      and eval('return #vim.api.nvim_tabpage_list_wins(0)') == reload_windows,
    'Reload click must not alter the current pane, tab, buffer, or mode before restart'
  )
  request('nvim_input', 'q')
  wait_for('return to Files from Extensions', function()
    return eval("return require('modules.sidebar').view") == 'files'
  end)
  print('PASS: Settings sidebar icons, persist, and reload')

  -- Ctrl+P must add a mid-editor tab. Vim :edit on a blank [New] buffer replaces it.
  eval("require('modules.tabs').new()")
  wait_for('blank editor tab before Ctrl-P', function()
    return eval("return vim.api.nvim_buf_get_name(0) == ''")
  end)
  local blank_tab = eval('return vim.api.nvim_get_current_buf()')
  local count_non_floating = [[
    local n = 0
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_get_config(w).relative == '' then
        n = n + 1
      end
    end
    return n
  ]]
  local wins_before_find = eval(count_non_floating)
  eval([[
    vim.api.nvim_create_user_command('FindProjectFiles', function()
      require('modules.tabs').open_from_fzf({ vim.env.E2E_DIR .. '/repo/new.txt' })
    end, { force = true })
  ]])
  request('nvim_input', '<C-p>')
  wait_for('Ctrl-P opening a file tab', function()
    return eval("return vim.api.nvim_buf_get_name(0):find('new.txt', 1, true) ~= nil")
  end)
  assert(in_mid_editor(), 'Ctrl-P should open the file in the mid editor')
  assert(
    eval(count_non_floating) == wins_before_find,
    'Ctrl-P should reuse the mid editor, not split like a new Vim window'
  )
  assert(
    eval(
      string.format(
        'return vim.api.nvim_buf_is_valid(%d) and vim.bo[%d].buflisted and vim.api.nvim_get_current_buf() ~= %d',
        blank_tab,
        blank_tab,
        blank_tab
      )
    ),
    'Ctrl-P should keep the previous tab instead of replacing it like :edit'
  )
  local file_tabs = eval([[
    local n = 0
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(buf):find('new.txt', 1, true) and require('modules.tabs').editor_buf(buf) then
        n = n + 1
      end
    end
    return n
  ]])
  request('nvim_input', '<C-p>')
  wait_for('Ctrl-P focusing an already open file', function()
    return eval("return vim.api.nvim_buf_get_name(0):find('new.txt', 1, true) ~= nil")
  end)
  assert(eval([[
      local n = 0
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_get_name(buf):find('new.txt', 1, true) and require('modules.tabs').editor_buf(buf) then
          n = n + 1
        end
      end
      return n
    ]]) == file_tabs, 'Ctrl-P should switch to an existing tab instead of duplicating it')
  print('PASS: Ctrl-P opens a new mid-editor tab')

  eval([[
    vim.api.nvim_set_current_win(require('modules.tabs').editor_win() or 0)
    vim.g.e2e_image_open = nil
    vim.cmd.edit(vim.fn.fnameescape(vim.env.E2E_DIR .. '/repo/photo.png'))
  ]])
  wait_for('system image opener from :edit', function()
    return eval([[
      local opened = vim.g.e2e_image_open or ''
      local name = vim.api.nvim_buf_get_name(0)
      return opened:find('photo.png', 1, true)
        and not name:find('photo.png', 1, true)
        and vim.bo.filetype ~= 'image-preview'
        and require('modules.tabs').editor_win() ~= nil
    ]])
  end)
  assert(
    eval([[
      local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
      return not text:find('\137PNG', 1, true) and not text:find('\27', 1, true)
    ]]),
    'opening an image must not dump file bytes into the editor'
  )
  assert(
    eval([[
      local cmd = require('modules.images').command(vim.env.E2E_DIR .. '/repo/photo.png')
      local bin = cmd and vim.fn.fnamemodify(cmd[1], ':t') or ''
      return cmd
        and cmd[#cmd]:find('photo.png', 1, true)
        and (bin == 'open' or bin == 'xdg-open' or bin == 'gio')
        and (bin ~= 'gio' or cmd[2] == 'open')
    ]]),
    'macOS should use open and Linux should use xdg-open'
  )
  assert(eval("return vim.fn.exists(':ImageOpen')") == 2, 'ImageOpen command missing')
  assert(eval("return vim.fn.exists(':ImagePreview')") == 0, 'in-editor image preview commands must be gone')
  eval([[
    vim.g.e2e_image_open = nil
    require('modules.tabs').open(vim.env.E2E_DIR .. '/repo/missing-tool.png')
  ]])
  wait_for('system image opener from tabs.open', function()
    return eval([[
      local opened = vim.g.e2e_image_open or ''
      local name = vim.api.nvim_buf_get_name(0)
      return opened:find('missing-tool.png', 1, true)
        and not name:find('missing-tool.png', 1, true)
    ]])
  end)
  eval([[
    vim.cmd.edit(vim.fn.fnameescape(vim.env.E2E_DIR .. '/repo/new.txt'))
  ]])
  wait_for('text files stay ordinary buffers', function()
    return eval([[
      return vim.api.nvim_buf_get_name(0):find('new.txt', 1, true)
        and vim.bo.filetype ~= 'image-preview'
    ]])
  end)
  print('PASS: image files open in the system viewer')

  eval([[
    local agents = require('modules.agents')
    agents.last_sent = nil
    local editor = require('modules.tabs').editor_win()
    vim.api.nvim_set_current_win(editor)
    vim.cmd.stopinsert()
    local path = vim.env.E2E_DIR .. '/repo/app.ts'
    vim.cmd.edit(vim.fn.fnameescape(path))
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'alpha', 'beta', 'gamma' })
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
  ]])
  assert(eval("return vim.fn.maparg('<leader>as', 'n')") ~= '', 'Add selection shortcut missing')
  assert(eval("return vim.fn.exists(':AddSelectionToChat')") == 2, 'AddSelectionToChat command missing')
  assert(eval("return vim.fn.exists(':PasteToChat')") == 2, 'PasteToChat command missing')
  request('nvim_input', ' as')
  wait_for('add selection to chat', function()
    return eval([[
      local sent = require('modules.agents').last_sent or ''
      return sent:find('@', 1, true) and sent:find('app.ts:2', 1, true)
        and vim.api.nvim_get_current_win() == require('modules.agents').win
    ]])
  end)
  request('nvim_input', '<C-\\><C-n>')
  wait_for('normal mode before preparing visual chat attachment', function()
    return request('nvim_get_mode').mode == 'n'
  end)
  eval([[
    local agents = require('modules.agents')
    agents.last_sent = nil
    local editor = require('modules.tabs').editor_win()
    vim.api.nvim_set_current_win(editor)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd('normal! V2j')
    vim.cmd.AddSelectionToChat()
  ]])
  wait_for('add visual selection to chat', function()
    return eval([[
      local sent = require('modules.agents').last_sent or ''
      return sent:find('app.ts:1-3', 1, true)
    ]])
  end)
  eval([[
    local agents = require('modules.agents')
    agents.last_sent = nil
    local editor = require('modules.tabs').editor_win()
    vim.api.nvim_set_current_win(editor)
    vim.cmd.stopinsert()
    require('modules.context_menu').editor(vim.api.nvim_get_current_buf())
  ]])
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Add selection to chat')]]),
    'editor right-click menu should offer Add selection to chat'
  )
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Add file to chat')]]),
    'editor menu should offer Add file to chat'
  )
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Paste')]]),
    'editor menu should keep the default Paste action'
  )
  assert(
    eval([[return vim.tbl_contains(require('modules.context_menu').labels(), 'Go to definition')]]),
    'editor menu should keep the default Go to definition action'
  )
  assert(
    eval([[
      local labels = require('modules.context_menu').labels()
      return labels[#labels] == 'Add selection to chat'
        and labels[#labels - 1] == 'Add file to chat'
    ]]),
    'editor menu should append the chat actions after every default entry'
  )
  assert(
    eval([[return vim.fn.maparg('<RightMouse>', 'n') == '']]),
    'editor buffers must not override RightMouse so the native popup stays intact'
  )
  assert(
    eval([[return vim.fn.maparg('<RightMouse>', 'v') == '']]),
    'visual mode must not override RightMouse so the native popup stays intact'
  )
  assert(
    eval([[return vim.fn.exists(':AddSelectionToChat')]]) == 2,
    'AddSelectionToChat command missing for the native popup'
  )
  eval([[
    local labels = require('modules.context_menu').labels()
    for i, label in ipairs(labels) do
      if label == 'Add selection to chat' then
        require('modules.context_menu').select(i)
        break
      end
    end
  ]])
  wait_for('editor menu add selection', function()
    return eval([[
      local sent = require('modules.agents').last_sent or ''
      return sent:find('app.ts:', 1, true)
    ]])
  end)
  eval([[
    local agents = require('modules.agents')
    agents.last_sent = nil
    local editor = require('modules.tabs').editor_win()
    vim.api.nvim_set_current_win(editor)
    vim.cmd.stopinsert()
    local before = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
    vim.g.e2e_paste_before = before
    require('modules.images').consume_paste({ vim.env.E2E_DIR .. '/repo/photo.png' })
  ]])
  wait_for('paste image path into chat', function()
    return eval([[
      local sent = require('modules.agents').last_sent or ''
      local editor = require('modules.tabs').editor_win()
      local buf = editor and vim.api.nvim_win_get_buf(editor) or 0
      local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
      return sent:find('photo.png', 1, true)
        and vim.api.nvim_get_current_win() == require('modules.agents').win
        and text == vim.g.e2e_paste_before
    ]])
  end)
  eval([[
    local agents = require('modules.agents')
    agents.last_sent = nil
    require('modules.images')._save_clipboard = function()
      return vim.env.E2E_DIR .. '/repo/photo.png'
    end
    vim.fn.setreg('+', '')
    require('modules.images').paste()
    require('modules.images')._save_clipboard = nil
  ]])
  wait_for('clipboard image paste into chat', function()
    return eval([[
      local sent = require('modules.agents').last_sent or ''
      return sent:find('photo.png', 1, true)
        and vim.api.nvim_get_current_win() == require('modules.agents').win
    ]])
  end)
  eval([[
    local agents = require('modules.agents')
    agents.last_sent = nil
    require('modules.images').handle_drop({ vim.env.E2E_DIR .. '/repo/app.ts' })
  ]])
  wait_for('drop file into chat', function()
    return eval([[
      local sent = require('modules.agents').last_sent or ''
      return sent:find('app.ts', 1, true)
        and vim.api.nvim_get_current_win() == require('modules.agents').win
    ]])
  end)
  eval([[
    local agents = require('modules.agents')
    agents.last_sent = nil
    require('modules.context_menu').tree({ type = 'file', absolute_path = vim.env.E2E_DIR .. '/repo/new.txt' })
    local labels = require('modules.context_menu').labels()
    for i, label in ipairs(labels) do
      if label == 'Add file to chat' then
        require('modules.context_menu').select(i)
        return
      end
    end
    error('Add file to chat missing from file tree menu')
  ]])
  wait_for('tree add file to chat', function()
    return eval([[
      local sent = require('modules.agents').last_sent or ''
      return sent:find('new.txt', 1, true)
    ]])
  end)
  eval([[
    local agents = require('modules.agents')
    agents.last_sent = nil
    local buf = require('modules.tabs').editor_win() and vim.api.nvim_win_get_buf(require('modules.tabs').editor_win())
    _G.EditorTabClick(buf, 0, 'r')
    local labels = require('modules.context_menu').labels()
    for i, label in ipairs(labels) do
      if label == 'Add file to chat' then
        require('modules.context_menu').select(i)
        return
      end
    end
    error('Add file to chat missing from editor tab menu')
  ]])
  wait_for('tab add file to chat', function()
    return eval([[
      local sent = require('modules.agents').last_sent or ''
      return sent:find('@', 1, true)
    ]])
  end)
  print('PASS: paste drop and add selection or file to chat')

  -- Brand symbols & custom floating AI agent picker (Ctrl+], :AgentSelect, Ctrl+T, +).
  eval([[
    vim.api.nvim_set_current_win(require('modules.tabs').editor_win() or 0)
    vim.cmd.stopinsert()
  ]])
  request('nvim_input', '<Esc>')
  wait_for('editor normal mode before agent picker', function()
    return request('nvim_get_mode').mode == 'n'
  end)
  assert(
    eval([[
      local icons = require('modules.icons')
      local picker = require('modules.agents.picker')
      local order = require('modules.agents').order
      local seen = {}
      for _, name in ipairs(order) do
        local glyph, hl = icons.agent_glyph(name)
        if type(glyph) ~= 'string' or glyph == '' or glyph == ' ' or seen[glyph] then
          return false
        end
        if vim.fn.strdisplaywidth(glyph) ~= 1 then
          return false
        end
        local def = vim.api.nvim_get_hl(0, { name = hl, link = false })
        if not def or not def.fg then
          return false
        end
        local art = picker.ascii[name]
        if type(art) ~= 'table' or #art ~= 7 then
          return false
        end
        for _, line in ipairs(art) do
          if line:find('[^\32-\126]') then
            return false
          end
        end
        seen[glyph] = true
      end
      return require('modules.appearance').keeps_fill('AgentPickerSel') == true
    ]]),
    'all 5 AI agents need distinct 1-cell glyphs, brand colors, and 7-line pure-ASCII logos'
  )

  local picker_origin = request('nvim_get_current_win')
  local sessions_before_picker = eval("return vim.tbl_count(require('modules.agents').sessions)")
  request('nvim_input', '<C-]>')
  wait_for('Ctrl+] opens floating agent picker', function()
    return eval("return require('modules.agents.picker').visible()")
  end)
  local picker_info = eval([[
    local picker = require('modules.agents.picker')
    local st = picker.state()
    local cfg = vim.api.nvim_win_get_config(st.win)
    local text = table.concat(vim.api.nvim_buf_get_lines(st.buf, 0, -1, false), '\n')
    local sel = vim.api.nvim_get_hl(0, { name = 'AgentPickerSel', link = false })
    return {
      relative = cfg.relative,
      ft = vim.bo[st.buf].filetype,
      selected = st.selected,
      items = st.items,
      wide = st.wide,
      text = text,
      sel_has_bg = sel.bg ~= nil,
    }
  ]])
  assert(picker_info.relative == 'editor', 'agent picker must open as a floating modal')
  assert(picker_info.ft == 'setup-agent-picker', 'agent picker filetype mismatch: ' .. tostring(picker_info.ft))
  assert(picker_info.wide, 'agent picker should render two-column layout at 120 cols')
  assert(picker_info.sel_has_bg, 'selected agent row must keep its accent fill')
  assert(
    picker_info.selected == 'codex' and #picker_info.items == 5,
    'picker should list all 5 agents starting on codex'
  )
  for _, needle in ipairs({ 'Codex', 'Cursor Agent', 'Claude', 'OpenCode', 'Antigravity', '●', ".' /--\\ '." }) do
    assert(picker_info.text:find(needle, 1, true), 'agent picker missing ' .. needle .. ':\n' .. picker_info.text)
  end

  -- Moving down updates selection and right-hand ASCII brand art.
  request('nvim_input', 'j')
  wait_for('j moves picker to cursor', function()
    return eval("return require('modules.agents.picker').state().selected") == 'cursor'
  end)
  local cursor_preview = eval([[
    local st = require('modules.agents.picker').state()
    return table.concat(vim.api.nvim_buf_get_lines(st.buf, 0, -1, false), '\n')
  ]])
  assert(
    cursor_preview:find('|    | \\   |', 1, true) and cursor_preview:find("'.__.'", 1, true),
    'moving selection should switch ASCII preview to Cursor:\n' .. cursor_preview
  )
  request('nvim_input', 'k')
  wait_for('k moves picker back to codex', function()
    return eval("return require('modules.agents.picker').state().selected") == 'codex'
  end)

  -- Esc closes without creating a session and restores focus.
  request('nvim_input', '<Esc>')
  wait_for('Esc closes agent picker', function()
    return eval("return not require('modules.agents.picker').visible()")
  end)
  assert(request('nvim_get_current_win') == picker_origin, 'closing picker should restore origin window')
  assert(
    eval("return vim.tbl_count(require('modules.agents').sessions)") == sessions_before_picker,
    'cancelling picker must not open a new chat tab'
  )

  -- :AgentSelect + live '/' filter ranks prefix match first, narrows to 1 item, and opens Antigravity.
  eval('vim.cmd.AgentSelect()')
  wait_for(':AgentSelect opens picker', function()
    return eval("return require('modules.agents.picker').visible()")
  end)
  request('nvim_input', '/ant')
  wait_for('live filter ranks antigravity ahead of Anthropic/Claude', function()
    return eval([[
      local st = require('modules.agents.picker').state()
      return st.filtering and #st.items == 2 and st.selected == 'antigravity'
    ]])
  end)
  request('nvim_input', 'ig')
  wait_for('live filter narrows picker to antigravity', function()
    return eval([[
      local st = require('modules.agents.picker').state()
      return st.filtering and #st.items == 1 and st.selected == 'antigravity'
    ]])
  end)
  local agy_preview = eval([[
    local st = require('modules.agents.picker').state()
    return table.concat(vim.api.nvim_buf_get_lines(st.buf, 0, -1, false), '\n')
  ]])
  assert(agy_preview:find('/ /()\\ \\', 1, true), 'filtered preview should render Antigravity ASCII art')
  request('nvim_input', '<CR>')
  wait_for('Enter in filtered picker opens Antigravity tab', function()
    return eval([[
      local a = require('modules.agents')
      return not require('modules.agents.picker').visible()
        and vim.tbl_count(a.sessions) == ]] .. (sessions_before_picker + 1) .. [[
        and a.sessions[a.active]
        and a.sessions[a.active].name == 'antigravity'
    ]])
  end)
  local agy_bar = eval([[
    local win = require('modules.agents').win
    return vim.api.nvim_eval_statusline(vim.wo[win].winbar, { use_winbar = true, winid = win }).str
  ]])
  local agy_glyph = eval("return require('modules.icons').agent_glyph('antigravity')")
  assert(agy_bar:find(agy_glyph, 1, true), 'Antigravity chat tab should show its custom brand glyph: ' .. agy_bar)

  -- Ctrl+T from terminal chat input opens the picker; quick-pick '3' opens Claude.
  wait_for('terminal mode in chat before Ctrl+T', function()
    return request('nvim_get_mode').mode == 't'
  end)
  local before_claude = eval("return vim.tbl_count(require('modules.agents').sessions)")
  request('nvim_input', '<C-t>')
  wait_for('Ctrl+T in chat opens floating picker', function()
    return eval("return require('modules.agents.picker').visible()")
  end)
  request('nvim_input', '3')
  wait_for('number key 3 picks Claude', function()
    return eval([[
      local a = require('modules.agents')
      return not require('modules.agents.picker').visible()
        and vim.tbl_count(a.sessions) == ]] .. (before_claude + 1) .. [[
        and a.sessions[a.active]
        and a.sessions[a.active].name == 'claude'
    ]])
  end)

  -- Clicking '+' opens picker; clicking OpenCode row opens an OpenCode chat tab.
  local before_opencode = eval("return vim.tbl_count(require('modules.agents').sessions)")
  eval("_G.ChatTabNew(0, 0, 'l')")
  wait_for('+ click opens floating picker', function()
    return eval("return require('modules.agents.picker').visible()")
  end)
  local opencode_click = eval([[
    local st = require('modules.agents.picker').state()
    local pos = vim.api.nvim_win_get_position(st.win)
    local lines = vim.api.nvim_buf_get_lines(st.buf, 0, -1, false)
    for i, line in ipairs(lines) do
      if line:find('OpenCode', 1, true) then
        -- Border occupies +1 row and +1 col around floating content.
        return { row = pos[1] + i, col = pos[2] + 8 }
      end
    end
    error('OpenCode row missing in picker')
  ]])
  request('nvim_input_mouse', 'left', 'press', '', 0, opencode_click.row, opencode_click.col)
  request('nvim_input_mouse', 'left', 'release', '', 0, opencode_click.row, opencode_click.col)
  wait_for('mouse click on OpenCode opens tab', function()
    return eval([[
      local a = require('modules.agents')
      return not require('modules.agents.picker').visible()
        and vim.tbl_count(a.sessions) == ]] .. (before_opencode + 1) .. [[
        and a.sessions[a.active]
        and a.sessions[a.active].name == 'opencode'
    ]])
  end)

  -- Empty filter + clear + missing binary indicator + q cancel.
  eval([[
    local old_path = vim.env.PATH
    vim.env.PATH = ''
    require('modules.agents').select()
    vim.g._e2e_missing_text = table.concat(
      vim.api.nvim_buf_get_lines(require('modules.agents.picker').state().buf, 0, -1, false),
      '\n'
    )
    vim.env.PATH = old_path
  ]])
  assert(
    eval("return vim.g._e2e_missing_text:find('○ Not on PATH', 1, true) ~= nil"),
    'picker should show Not on PATH badge when a CLI binary is missing'
  )
  -- Ctrl+O inside the floating chat picker must not replace the picker with an editor buffer.
  local picker_before_o = eval("return require('modules.agents.picker').state()")
  request('nvim_input', '<C-o>')
  assert(
    eval(string.format(
      [[
      local st = require('modules.agents.picker').state()
      return st.visible and st.win == %d and st.buf == %d and vim.api.nvim_win_get_buf(st.win) == st.buf
    ]],
      picker_before_o.win,
      picker_before_o.buf
    )),
    'Ctrl+O must not replace the floating AI chat picker buffer'
  )
  request('nvim_input', '/zzzz')
  wait_for('unmatched filter renders empty state', function()
    return eval([[
      local st = require('modules.agents.picker').state()
      local text = table.concat(vim.api.nvim_buf_get_lines(st.buf, 0, -1, false), '\n')
      return #st.items == 0 and text:find('No matching agents', 1, true) ~= nil
    ]])
  end)
  request('nvim_input', '<Esc>')
  wait_for('Esc leaves filter insert mode', function()
    return eval("return not require('modules.agents.picker').state().filtering")
  end)
  request('nvim_input', '<BS>')
  wait_for('BS clears filter and restores all 5 agents', function()
    return eval("return #require('modules.agents.picker').state().items == 5")
  end)
  request('nvim_input', 'q')
  wait_for('q closes picker', function()
    return eval("return not require('modules.agents.picker').visible()")
  end)
  -- Close the extra sessions opened by the picker checks so later Antigravity tests start cleanly.
  eval([[
    local a = require('modules.agents')
    local ids = vim.tbl_keys(a.sessions)
    table.sort(ids)
    while #ids > ]] .. sessions_before_picker .. [[ do
      a.close(table.remove(ids))
    end
  ]])
  print('PASS: AI agent brand glyphs, ASCII logos, and floating chat picker')

  -- Focus control regression tests: clicking agent pane from visual mode & picker interactions.
  eval([[
    local a = require('modules.agents')
    if not (a.win and vim.api.nvim_win_is_valid(a.win)) then
      a.focus_active()
    end
  ]])
  wait_for('agent pane is visible', function()
    return eval("local a = require('modules.agents'); return a.win ~= nil and vim.api.nvim_win_is_valid(a.win)")
  end)
  eval([[
    vim.api.nvim_set_current_win(require('modules.tabs').editor_win() or 0)
    vim.cmd.stopinsert()
  ]])
  request('nvim_input', 'v')
  wait_for('editor enters visual mode', function()
    return request('nvim_get_mode').mode == 'v'
  end)
  local agent_pos = eval([[
    local pos = vim.fn.win_screenpos(require('modules.agents').win)
    return { row = pos[1], col = pos[2] }
  ]])
  request('nvim_input_mouse', 'left', 'press', '', 0, agent_pos.row, agent_pos.col)
  request('nvim_input_mouse', 'left', 'release', '', 0, agent_pos.row, agent_pos.col)
  wait_for('clicking agent pane from visual mode enters terminal mode', function()
    return eval("return vim.api.nvim_get_current_win() == require('modules.agents').win")
      and request('nvim_get_mode').mode == 't'
  end)

  -- Visual mode inside agent pane -> clicking agent pane returns to terminal mode.
  request('nvim_input', '<C-\\><C-n>v')
  wait_for('agent pane enters visual mode', function()
    return request('nvim_get_mode').mode == 'v'
  end)
  request('nvim_input_mouse', 'left', 'press', '', 0, agent_pos.row, agent_pos.col)
  request('nvim_input_mouse', 'left', 'release', '', 0, agent_pos.row, agent_pos.col)
  wait_for('clicking agent pane from its own visual mode enters terminal mode', function()
    return eval("return vim.api.nvim_get_current_win() == require('modules.agents').win")
      and request('nvim_get_mode').mode == 't'
  end)

  -- Clicking outside AgentSelect onto agent pane closes picker and keeps terminal mode.
  eval('vim.cmd.AgentSelect()')
  wait_for('AgentSelect opens over agent pane', function()
    return eval("return require('modules.agents.picker').visible()")
  end)
  request('nvim_input_mouse', 'left', 'press', '', 0, agent_pos.row, agent_pos.col)
  request('nvim_input_mouse', 'left', 'release', '', 0, agent_pos.row, agent_pos.col)
  wait_for('clicking agent pane closes picker and enters terminal mode', function()
    return eval("return not require('modules.agents.picker').visible()")
      and eval("return vim.api.nvim_get_current_win() == require('modules.agents').win")
      and request('nvim_get_mode').mode == 't'
  end)

  -- Clicking an item in AgentSelect while filtering in Insert mode selects it.
  eval('vim.cmd.AgentSelect()')
  wait_for('AgentSelect opens for filter click test', function()
    return eval("return require('modules.agents.picker').visible()")
  end)
  request('nvim_input', '/')
  wait_for('picker enters filter insert mode', function()
    return eval("return require('modules.agents.picker').state().filtering") and request('nvim_get_mode').mode == 'i'
  end)
  local item_pos = eval([[
    local st = require('modules.agents.picker').state()
    local pos = vim.fn.win_screenpos(st.win)
    return { row = pos[1] + 2, col = pos[2] + 1 }
  ]])
  request('nvim_input_mouse', 'left', 'press', '', 0, item_pos.row, item_pos.col)
  request('nvim_input_mouse', 'left', 'release', '', 0, item_pos.row, item_pos.col)
  wait_for('clicking picker item in filter insert mode selects and closes picker', function()
    return eval("return not require('modules.agents.picker').visible()")
  end)
  eval([[
    local a = require('modules.agents')
    local ids = vim.tbl_keys(a.sessions)
    table.sort(ids)
    while #ids > ]] .. sessions_before_picker .. [[ do
      a.close(table.remove(ids))
    end
  ]])
  print('PASS: agent focus control and picker mouse/mode regressions')

  -- Panel width settings & agent fullscreen/minimize toggle.
  eval([[
    local a = require('modules.agents')
    if not (a.win and vim.api.nvim_win_is_valid(a.win)) then
      a.focus_active()
    end
  ]])
  wait_for('agent pane open for resize/fullscreen test', function()
    return eval("local a = require('modules.agents'); return a.win ~= nil and vim.api.nvim_win_is_valid(a.win)")
  end)
  local before_w = eval("return vim.api.nvim_win_get_width(require('modules.agents').win)")
  eval("require('modules.settings').set('agent_width', 40)")
  wait_for('agent_width setting live-resizes agent pane', function()
    return eval("return vim.api.nvim_win_get_width(require('modules.agents').win)") > before_w
  end)
  local sidebar_w = eval('return math.floor(vim.o.columns * 40 / 100)')
  eval('vim.cmd.AgentFullscreen()')
  wait_for('AgentFullscreen expands agent pane', function()
    return eval("return require('modules.agents').fullscreen == true")
      and eval("return vim.api.nvim_win_get_width(require('modules.agents').win)") > sidebar_w
  end)
  eval('vim.cmd.AgentFullscreen()')
  wait_for('AgentFullscreen minimizes back to right sidebar width', function()
    return eval("return require('modules.agents').fullscreen == false")
      and eval("return vim.api.nvim_win_get_width(require('modules.agents').win)") == sidebar_w
  end)
  eval("require('modules.settings').set('agent_width', 28)")
  print('PASS: panel width settings and agent fullscreen toggle')

  eval([[
    vim.api.nvim_set_current_win(require('modules.tabs').editor_win() or 0)
    vim.cmd.stopinsert()
  ]])
  request('nvim_input', '<Esc>')
  wait_for('editor back in normal mode', function()
    return request('nvim_get_mode').mode == 'n'
  end)

  eval([[
    local path = vim.env.E2E_DIR .. '/agy-cache.json'
    vim.fn.writefile({ vim.json.encode({ [vim.fn.getcwd()] = '11111111-aaaa-4bbb-8ccc-111111111111' }) }, path)
  ]])
  local before_agy = eval("return vim.tbl_count(require('modules.agents').sessions)")
  assert(eval("return vim.fn.maparg('<leader>aa', 'n')") ~= '', 'Antigravity shortcut missing')
  assert(eval("return vim.fn.exists(':Antigravity')") == 2, 'Antigravity command missing')
  assert(request('nvim_get_mode').mode == 'n', 'Antigravity shortcut needs normal-mode editor focus')
  request('nvim_input', ' aa')
  wait_for('Antigravity chat shortcut', function()
    return eval("return vim.tbl_count(require('modules.agents').sessions)") == before_agy + 1
      and eval([[local a = require('modules.agents'); return a.sessions[a.active].name]]) == 'antigravity'
  end)
  assert(
    eval([[local a = require('modules.agents'); return a.sessions[a.active].uuid == nil]]),
    'new Antigravity chat must not reuse a stale cached conversation'
  )
  wait_for('Antigravity new-session argv', function()
    local f = io.open(vim.env.E2E_DIR .. '/agy-args', 'r')
    if not f then
      return false
    end
    local args = f:read('*a')
    f:close()
    return args == '\n'
  end)
  eval([[
    local path = vim.env.E2E_DIR .. '/agy-cache.json'
    vim.fn.writefile({ vim.json.encode({ [vim.fn.getcwd()] = '22222222-bbbb-4ccc-8ddd-222222222222' }) }, path)
    require('modules.session').save()
  ]])
  assert(
    eval([[
    local a = require('modules.agents')
    local id = a.sessions[a.active].uuid
    local saved = table.concat(vim.fn.readfile(require('modules.session').file()), '\n')
    return id == '22222222-bbbb-4ccc-8ddd-222222222222' and saved:find(id, 1, true) ~= nil
  ]]),
    'Antigravity conversation ID must be saved with the project session'
  )
  eval([[
    local cwd = vim.fn.getcwd()
    local abs = vim.fn.fnamemodify(cwd, ':p'):gsub('/$', '')
    local codex_idx = vim.env.E2E_DIR .. '/codex-session-index.jsonl'
    vim.fn.writefile({
      vim.json.encode({ id = '00000000-1111-4222-8333-000000000000', cwd = abs }),
    }, codex_idx)
    local claude_dir = vim.env.E2E_DIR .. '/claude-projects/' .. abs:gsub('[^%w]', '-')
    vim.fn.mkdir(claude_dir, 'p')
    vim.fn.writefile({ '{}' }, claude_dir .. '/00000000-aaaa-4bbb-8ccc-000000000000.jsonl')
  ]])
  eval("require('modules.agents').new('codex')")
  local new_codex_id = eval("return require('modules.agents').active")
  eval("require('modules.agents').new('claude')")
  local new_claude_id = eval("return require('modules.agents').active")
  vim.wait(300)
  assert(
    eval(string.format(
      [[
      local a = require('modules.agents')
      return a.sessions[%d].uuid == nil and a.sessions[%d].uuid == nil
    ]],
      new_codex_id,
      new_claude_id
    )),
    'new codex and claude chats must ignore stale pre-existing session IDs'
  )
  eval([[
    local cwd = vim.fn.getcwd()
    local abs = vim.fn.fnamemodify(cwd, ':p'):gsub('/$', '')
    local codex_idx = vim.env.E2E_DIR .. '/codex-session-index.jsonl'
    vim.fn.writefile({
      vim.json.encode({ id = '00000000-1111-4222-8333-000000000000', cwd = abs }),
      vim.json.encode({ id = '12121212-3434-4565-8787-121212121212', cwd = abs }),
    }, codex_idx)
    local claude_dir = vim.env.E2E_DIR .. '/claude-projects/' .. abs:gsub('[^%w]', '-')
    vim.fn.writefile({ '{}' }, claude_dir .. '/34343434-5656-4787-8989-343434343434.jsonl')
    require('modules.session').save()
  ]])
  assert(
    eval(string.format(
      [[
      local a = require('modules.agents')
      local saved = table.concat(vim.fn.readfile(require('modules.session').file()), '\n')
      return a.sessions[%d].uuid == '12121212-3434-4565-8787-121212121212'
        and a.sessions[%d].uuid == '34343434-5656-4787-8989-343434343434'
        and saved:find('12121212-3434-4565-8787-121212121212', 1, true) ~= nil
        and saved:find('34343434-5656-4787-8989-343434343434', 1, true) ~= nil
        and saved:find('00000000-1111-4222-8333-000000000000', 1, true) == nil
        and saved:find('00000000-aaaa-4bbb-8ccc-000000000000', 1, true) == nil
    ]],
      new_codex_id,
      new_claude_id
    )),
    'session.save must capture pending codex and claude session IDs without keeping old chats'
  )
  eval(string.format(
    [[
    local a = require('modules.agents')
    a.close(%d)
    a.close(%d)
  ]],
    new_codex_id,
    new_claude_id
  ))

  eval("vim.api.nvim_set_current_win(require('modules.tabs').editor_win()); vim.cmd.stopinsert()")

  assert(
    eval([[
    local a = require('modules.agents')
    return not a.is_cli('gemini')
      and vim.fn.exists(':Gemini') == 0
      and vim.fn.maparg('<leader>ag', 'n') == ''
      and a.is_cli('claude') and a.is_cli('opencode') and a.is_cli('antigravity')
      and #a.order == 5
      and a.order[3] == 'claude' and a.order[4] == 'opencode'
      and a.order[5] == 'antigravity'
  ]]),
    'Claude, OpenCode, and Antigravity must be registered chat CLIs without Gemini'
  )
  eval("require('modules.agents').new('codex', { uuid = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee' })")
  wait_for('codex resume argv', function()
    local f = io.open(vim.env.E2E_DIR .. '/codex-args', 'r')
    if not f then
      return false
    end
    local args = f:read('*a')
    f:close()
    return args:find('resume aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee', 1, true)
  end)
  eval("require('modules.agents').new('cursor', { uuid = '11111111-2222-4333-8444-555555555555' })")
  wait_for('agent resume argv', function()
    local f = io.open(vim.env.E2E_DIR .. '/agent-args', 'r')
    if not f then
      return false
    end
    local args = f:read('*a')
    f:close()
    return args:find('--resume=11111111-2222-4333-8444-555555555555', 1, true)
  end)
  eval("require('modules.agents').new('claude', { uuid = '33333333-4444-4555-8666-777777777777' })")
  wait_for('claude resume argv', function()
    local f = io.open(vim.env.E2E_DIR .. '/claude-args', 'r')
    if not f then
      return false
    end
    local args = f:read('*a')
    f:close()
    return args:find('--resume 33333333-4444-4555-8666-777777777777', 1, true)
  end)
  eval("require('modules.agents').new('opencode', { uuid = 'ses_deadbeefcafebabe' })")
  wait_for('opencode resume argv', function()
    local f = io.open(vim.env.E2E_DIR .. '/opencode-args', 'r')
    if not f then
      return false
    end
    local args = f:read('*a')
    f:close()
    return args:find('--session ses_deadbeefcafebabe', 1, true)
  end)
  eval("require('modules.agents').new('antigravity', { uuid = '33333333-cccc-4ddd-8eee-333333333333' })")
  wait_for('Antigravity resume argv', function()
    local f = io.open(vim.env.E2E_DIR .. '/agy-args', 'r')
    if not f then
      return false
    end
    local args = f:read('*a')
    f:close()
    return args:find('--conversation 33333333-cccc-4ddd-8eee-333333333333', 1, true)
  end)
  eval("require('modules.agents').new('opencode')")
  wait_for('opencode new session argv', function()
    local f = io.open(vim.env.E2E_DIR .. '/opencode-args', 'r')
    if not f then
      return false
    end
    local args = f:read('*a')
    f:close()
    return args:find('--session ses_', 1, true)
  end)
  eval([[
    require('modules.session').restore_chats({
      chats = {
        active = 1,
        sessions = {
          { name = 'codex', uuid = '99999999-aaaa-4bbb-8ccc-dddddddddddd', label = 'Codex saved' },
          { name = 'gemini', uuid = 'aaaa1111-bbbb-4ccc-8ddd-eeeeeeeeeeee', label = 'Gemini saved' },
          { name = 'claude', uuid = 'bbbb2222-cccc-4ddd-8eee-ffffffffffff', label = 'Claude saved' },
          { name = 'opencode', uuid = 'ses_cafef00d12345678', label = 'OpenCode saved' },
          { name = 'antigravity', uuid = '44444444-dddd-4eee-8fff-444444444444', label = 'Antigravity saved' },
        },
      },
    })
  ]])
  wait_for('restored chat uuid', function()
    return eval([[
      local found = { codex = false, gemini = false, claude = false, opencode = false, antigravity = false }
      for _, s in pairs(require('modules.agents').sessions) do
        if s.uuid == '99999999-aaaa-4bbb-8ccc-dddddddddddd' then found.codex = true end
        if s.uuid == 'aaaa1111-bbbb-4ccc-8ddd-eeeeeeeeeeee' then found.gemini = true end
        if s.uuid == 'bbbb2222-cccc-4ddd-8eee-ffffffffffff' then found.claude = true end
        if s.uuid == 'ses_cafef00d12345678' then found.opencode = true end
        if s.uuid == '44444444-dddd-4eee-8fff-444444444444' then found.antigravity = true end
      end
      return found.codex and not found.gemini and found.claude and found.opencode and found.antigravity
    ]])
  end)
  wait_for('restored codex resume argv', function()
    local f = io.open(vim.env.E2E_DIR .. '/codex-args', 'r')
    if not f then
      return false
    end
    local args = f:read('*a')
    f:close()
    return args:find('resume 99999999-aaaa-4bbb-8ccc-dddddddddddd', 1, true)
  end)
  wait_for('restored claude resume argv', function()
    local f = io.open(vim.env.E2E_DIR .. '/claude-args', 'r')
    if not f then
      return false
    end
    local args = f:read('*a')
    f:close()
    return args:find('--resume bbbb2222-cccc-4ddd-8eee-ffffffffffff', 1, true)
  end)
  wait_for('restored opencode session argv', function()
    local f = io.open(vim.env.E2E_DIR .. '/opencode-args', 'r')
    if not f then
      return false
    end
    local args = f:read('*a')
    f:close()
    return args:find('--session ses_cafef00d12345678', 1, true)
  end)
  wait_for('restored Antigravity conversation argv', function()
    local f = io.open(vim.env.E2E_DIR .. '/agy-args', 'r')
    if not f then
      return false
    end
    local args = f:read('*a')
    f:close()
    return args:find('--conversation 44444444-dddd-4eee-8fff-444444444444', 1, true)
  end)
  print('PASS: session persist, unsaved buffers, UUID resume and NVIM_CLEAN')

  eval([[
    local a = require('modules.agents')
    local keep = a.active
    local extra = {}
    for id, _ in pairs(a.sessions) do
      if id ~= keep then extra[#extra + 1] = id end
    end
    for _, id in ipairs(extra) do a.close(id) end
    vim.fn.jobstop(a.sessions[keep].job)
  ]])
  wait_for('last exited agent chat to close the pane', function()
    return eval([[
      local a = require('modules.agents')
      return vim.tbl_count(a.sessions) == 0
        and (a.win == nil or not vim.api.nvim_win_is_valid(a.win))
    ]])
  end)
  print('PASS: last agent process exit closes the chat pane')

  eval("require('modules.agents').new('cursor')")
  wait_for('replacement chat for Ctrl-Q', function()
    return eval([[
      local a = require('modules.agents')
      return vim.tbl_count(a.sessions) == 1
        and a.win ~= nil
        and vim.api.nvim_win_is_valid(a.win)
    ]])
  end)
  eval("vim.api.nvim_set_current_win(require('modules.agents').win)")
  wait_for('terminal input before Ctrl-Q', function()
    return request('nvim_get_mode').mode == 't'
  end)

  request('nvim_input', '<C-q>')
  wait_for('Ctrl-Q quitting Neovim from terminal input', function()
    return exit_status ~= nil
  end)
  assert(exit_status == 0, 'Ctrl-Q should exit successfully')
end, debug.traceback)

pcall(function()
  watchdog:stop()
  watchdog:close()
end)
pcall(request, 'nvim_command', 'qa!')
vim.fn.jobstop(child)
if not ok then
  error(err)
end
