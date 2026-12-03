-- Chat CLIs in one shared pane (28% width). Switching tabs leaves the process
-- running. When a CLI exits, that chat tab closes. Sessions resume by ID:
-- `codex resume <uuid>`, `agent --resume=<uuid>`, `claude --resume <uuid>`,
-- `opencode --session <id>`, `agy --conversation <id>`.

local M = { sessions = {}, active = nil, win = nil, fullscreen = false }
local next_id = 0
local panel_resize

local function width()
  local ok, settings = pcall(require, 'modules.settings')
  if ok and settings.panel_width then
    return settings.panel_width('agent_width', 28)
  end
  return math.max(1, math.floor(vim.o.columns * 28 / 100))
end

local function wrap_resize(fn)
  if panel_resize then
    panel_resize.wrap(fn)
  else
    fn()
  end
end

local function valid_win()
  return M.win and vim.api.nvim_win_is_valid(M.win)
end

local function shutting_down()
  local loaded = package.loaded['modules.session']
  return loaded and loaded.exiting
end

-- A failed wipe can drop the session while the terminal buffer remains.
local function buf_for(id)
  local session = M.sessions[id]
  if session and vim.api.nvim_buf_is_valid(session.buf) then
    return session.buf
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.b[buf].chat_id == id then
      return buf
    end
  end
end

-- Every agent job gets a color TTY. Warp's TERM_PROGRAM makes Cursor emit
-- sequences libvterm cannot place (spaces in "Add a" / "Run Everything"
-- collapse). Speak xterm-256 instead. Pin dark so OSC 11 does not pick light.
function M.term_env()
  local env = {}
  for key, value in pairs(vim.fn.environ()) do
    if
      type(key) == 'string'
      and key ~= ''
      and type(value) == 'string'
      and key ~= 'NO_COLOR'
      and key ~= 'TERM_PROGRAM'
      and key ~= 'TERM_PROGRAM_VERSION'
      and not key:match('^WARP_')
    then
      env[key] = value
    end
  end
  env.TERM = 'xterm-256color'
  env.TERM_PROGRAM = 'xterm'
  env.COLORTERM = '256color'
  env.FORCE_COLOR = '2'
  env.CLICOLOR_FORCE = '1'
  env.TERM_THEME = 'dark'
  env.COLORFGBG = '15;0'
  return env
end

-- Chat session IDs are passed as argv elements, never through a shell.
local function persist_id(value)
  return type(value) == 'string' and #value >= 6 and #value <= 80 and value:match('^[%w%-_]+$') ~= nil
end

local function persist_uuid(value)
  return persist_id(value) and value:match('^[%x%-]+$') ~= nil and #value >= 8 and #value <= 64
end

local function persist()
  local ok, session = pcall(require, 'modules.session')
  if ok and not session.busy then
    session.save()
  end
end

local function known_ids(name)
  local seen = {}
  for _, session in pairs(M.sessions) do
    if session.name == name and persist_id(session.uuid) then
      seen[session.uuid] = true
    end
  end
  return seen
end

local function codex_index_path()
  return (vim.env.E2E_DIR and (vim.env.E2E_DIR .. '/codex-session-index.jsonl'))
    or vim.fn.expand('~/.codex/session_index.jsonl')
end

local function read_codex_rows()
  local fd = vim.uv.fs_open(codex_index_path(), 'r', 384)
  if not fd then
    return {}
  end
  local stat = vim.uv.fs_fstat(fd)
  local raw = stat and vim.uv.fs_read(fd, stat.size, 0) or ''
  vim.uv.fs_close(fd)
  local rows = {}
  for line in vim.gsplit(raw, '\n', { plain = true, trimempty = true }) do
    local ok, row = pcall(vim.json.decode, line)
    if ok and type(row) == 'table' then
      rows[#rows + 1] = row
    end
  end
  return rows
end

local function codex_baseline()
  local seen = {}
  for _, row in ipairs(read_codex_rows()) do
    local id = row.id or row.session_id or row.uuid
    if persist_uuid(id) then
      seen[id] = true
    end
  end
  return seen
end

local function newest_codex_uuid(cwd, known, baseline)
  local best
  local abs = vim.fn.fnamemodify(cwd, ':p'):gsub('/+$', '')
  for _, row in ipairs(read_codex_rows()) do
    local id = row.id or row.session_id or row.uuid
    local row_cwd = row.cwd or row.cwd_path or row.directory or row.workdir
    if persist_uuid(id) and not known[id] and not (baseline and baseline[id]) then
      local row_abs = row_cwd and vim.fn.fnamemodify(row_cwd, ':p'):gsub('/+$', '') or nil
      if not row_abs or row_abs == abs then
        best = id
      end
    end
  end
  return best
end

local function claude_project_dir(cwd)
  local abs = vim.fn.fnamemodify(cwd, ':p'):gsub('/$', '')
  local escaped = abs:gsub('[^%w]', '-')
  return (vim.env.E2E_DIR and (vim.env.E2E_DIR .. '/claude-projects/' .. escaped))
    or vim.fn.expand('~/.claude/projects/' .. escaped)
end

local function claude_baseline(cwd)
  local seen = {}
  local handle = vim.uv.fs_scandir(claude_project_dir(cwd))
  while handle do
    local name = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    local id = name:match('^([%x%-]+)%.jsonl$')
    if persist_uuid(id) then
      seen[id] = true
    end
  end
  return seen
end

local function newest_claude_uuid(cwd, known, baseline)
  local dir = claude_project_dir(cwd)
  local handle = vim.uv.fs_scandir(dir)
  local best, best_mtime
  while handle do
    local name = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    local id = name:match('^([%x%-]+)%.jsonl$')
    if persist_uuid(id) and not known[id] and not (baseline and baseline[id]) then
      local stat = vim.uv.fs_stat(dir .. '/' .. name)
      local mtime = stat and stat.mtime and ((stat.mtime.sec * 1e9) + (stat.mtime.nsec or 0)) or 0
      if not best_mtime or mtime >= best_mtime then
        best, best_mtime = id, mtime
      end
    end
  end
  return best
end

local function allocate_agent_uuid()
  if vim.fn.executable('agent') == 0 then
    return nil
  end
  local ok, result = pcall(function()
    return vim.system({ 'agent', 'create-chat' }, { timeout = 4000, text = true }):wait()
  end)
  if not ok or not result or result.code ~= 0 or type(result.stdout) ~= 'string' then
    return nil
  end
  local id = vim.trim(result.stdout)
  if persist_uuid(id) then
    return id
  end
  local matched = id:match('([%x%-][%x%-][%x%-][%x%-][%x%-][%x%-][%x%-][%x%-][%x%-]*)')
  return persist_uuid(matched) and matched or nil
end

local function capture_after_start(id, finder)
  local attempts = 0
  local function tick()
    attempts = attempts + 1
    local session = M.sessions[id]
    if not session or persist_id(session.uuid) then
      return
    end
    local uuid = finder(vim.fn.getcwd(), known_ids(session.name), session.capture_baseline)
    if uuid then
      session.uuid = uuid
      persist()
      return
    end
    if attempts < 8 then
      vim.defer_fn(tick, 250)
    end
  end
  vim.defer_fn(tick, 250)
end

-- bin is the executable. start() is a new chat; resume() restores a stored ID.
-- IDs are allocated locally or by the CLI, then passed as argv (not a shell string).
local CLIS = {
  codex = {
    bin = 'codex',
    prompt = 'Codex',
    command = 'Codex',
    prefix = 'Codex ',
    shortcut = '<Space>ac',
    description = 'OpenAI coding agent',
    aliases = { 'openai', 'gpt' },
    start = function()
      return { 'codex' }
    end,
    resume = function(id)
      return { 'codex', 'resume', id }
    end,
    baseline = codex_baseline,
    capture = newest_codex_uuid,
  },
  cursor = {
    bin = 'agent',
    prompt = 'Cursor Agent',
    command = 'CursorAgent',
    prefix = 'Agent ',
    shortcut = '<Space>au',
    description = 'Cursor terminal agent',
    aliases = { 'cursor', 'agent' },
    allocate = allocate_agent_uuid,
    start = function(id)
      if persist_id(id) then
        return { 'agent', '--resume=' .. id }
      end
      return { 'agent' }
    end,
    resume = function(id)
      return { 'agent', '--resume=' .. id }
    end,
  },
  claude = {
    bin = 'claude',
    prompt = 'Claude',
    command = 'Claude',
    prefix = 'Claude ',
    shortcut = '<Space>al',
    description = 'Anthropic coding agent',
    aliases = { 'anthropic' },
    start = function()
      return { 'claude' }
    end,
    resume = function(id)
      return { 'claude', '--resume', id }
    end,
    baseline = claude_baseline,
    capture = newest_claude_uuid,
  },
  opencode = {
    bin = 'opencode',
    prompt = 'OpenCode',
    command = 'OpenCode',
    prefix = 'OpenCode ',
    shortcut = '<Space>ao',
    description = 'Open-source coding agent',
    aliases = { 'oss', 'open' },
    allocate = function()
      return 'ses_' .. vim.fn.sha256(('%s:%s'):format(vim.uv.hrtime(), math.random())):sub(1, 16)
    end,
    start = function(id)
      if persist_id(id) then
        return { 'opencode', '--session', id }
      end
      return { 'opencode' }
    end,
    resume = function(id)
      return { 'opencode', '--session', id }
    end,
  },
  antigravity = {
    bin = 'agy',
    prompt = 'Antigravity',
    command = 'Antigravity',
    prefix = 'Antigravity ',
    shortcut = '<Space>aa',
    description = 'Google Antigravity agent',
    aliases = { 'agy', 'google' },
    start = function()
      return { 'agy' }
    end,
    resume = function(id)
      return { 'agy', '--conversation', id }
    end,
    baseline = function(cwd)
      return require('modules.agents.antigravity').latest(cwd, {})
    end,
    capture = function(cwd, known, baseline)
      local id = require('modules.agents.antigravity').latest(cwd, known)
      return id ~= baseline and id or nil
    end,
  },
}

M.order = { 'codex', 'cursor', 'claude', 'opencode', 'antigravity' }

local function open_count_for(name)
  local n = 0
  for _, session in pairs(M.sessions) do
    if session and session.name == name and not session.exited and vim.api.nvim_buf_is_valid(session.buf) then
      n = n + 1
    end
  end
  return n
end

function M.meta(name)
  local cli = CLIS[name]
  if not cli then
    return nil
  end
  return {
    name = name,
    bin = cli.bin,
    prompt = cli.prompt,
    command = cli.command,
    prefix = cli.prefix,
    shortcut = cli.shortcut,
    description = cli.description,
    aliases = vim.deepcopy(cli.aliases or {}),
    installed = vim.fn.executable(cli.bin) == 1,
    open_count = open_count_for(name),
  }
end

function M.list()
  local items = {}
  for _, name in ipairs(M.order) do
    items[#items + 1] = M.meta(name)
  end
  return items
end

function M.capture_pending()
  local ids = vim.tbl_keys(M.sessions)
  table.sort(ids, function(a, b)
    return a > b
  end)
  for _, id in ipairs(ids) do
    local session = M.sessions[id]
    local cli = session and CLIS[session.name]
    if session and not session.exited and cli and cli.capture and not persist_id(session.uuid) then
      session.uuid = cli.capture(vim.fn.getcwd(), known_ids(session.name), session.capture_baseline)
    end
  end
end

function M.is_cli(name)
  return CLIS[name] ~= nil
end

function M.is_chat(buf)
  return vim.b[buf].chat_id ~= nil
end

local mouse_gesture = nil

local function scrolled_up(win)
  return vim.api.nvim_win_call(win, function()
    return vim.fn.line('w$') < vim.fn.line('$')
  end)
end

local function clear_visual()
  local mode = vim.fn.mode()
  if mode:find('[vV\22]') then
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
  end
end

local function is_select_gesture(gesture, pos)
  local mode = vim.fn.mode()
  if mode:find('[vV\22sS\19]') then
    return true
  end
  if not gesture then
    return false
  end
  if gesture.dragged or gesture.multi then
    return true
  end
  return pos.winid ~= gesture.win
    or pos.line ~= gesture.line
    or pos.column ~= gesture.col
    or pos.screenrow ~= gesture.row
    or pos.screencol ~= gesture.scol
end

function M.on_mouse_press(pos, multi)
  if not pos or pos.winid == 0 or pos.line <= 0 or not vim.api.nvim_win_is_valid(pos.winid) then
    mouse_gesture = nil
    return
  end
  local buf = vim.api.nvim_win_get_buf(pos.winid)
  if not M.is_chat(buf) then
    mouse_gesture = nil
    return
  end
  mouse_gesture = {
    win = pos.winid,
    line = pos.line,
    col = pos.column,
    row = pos.screenrow,
    scol = pos.screencol,
    dragged = false,
    multi = multi == true,
  }
end

function M.on_mouse_drag(pos)
  if mouse_gesture then
    mouse_gesture.dragged = true
    return
  end
  if pos and pos.winid ~= 0 and vim.api.nvim_win_is_valid(pos.winid) then
    local buf = vim.api.nvim_win_get_buf(pos.winid)
    if M.is_chat(buf) then
      mouse_gesture = {
        win = pos.winid,
        line = pos.line,
        col = pos.column,
        row = pos.screenrow,
        scol = pos.screencol,
        dragged = true,
        multi = false,
      }
    end
  end
end

function M.on_mouse_release(pos)
  local gesture = mouse_gesture
  if not pos or pos.winid == 0 or pos.line <= 0 then
    mouse_gesture = nil
    return
  end
  vim.schedule(function()
    mouse_gesture = nil
    if not vim.api.nvim_win_is_valid(pos.winid) or vim.api.nvim_get_current_win() ~= pos.winid then
      return
    end
    local buf = vim.api.nvim_win_get_buf(pos.winid)
    local id = vim.b[buf].chat_id
    local session = M.sessions[id]
    if id and (not session or session.exited) then
      M.close(id)
      return
    end
    if not session or vim.bo[buf].buftype ~= 'terminal' then
      return
    end
    if is_select_gesture(gesture, pos) or scrolled_up(pos.winid) then
      return
    end
    vim.cmd.startinsert()
  end)
end

-- Enter terminal-input mode after the window actually owns the buffer.
local function focus_input(win, buf)
  vim.schedule(function()
    if mouse_gesture then
      return
    end
    if
      not vim.api.nvim_win_is_valid(win)
      or vim.api.nvim_get_current_win() ~= win
      or vim.api.nvim_win_get_buf(win) ~= buf
    then
      return
    end
    local id = vim.b[buf].chat_id
    local session = M.sessions[id]
    if not session or session.exited then
      M.close(id)
      return
    end
    if vim.bo[buf].buftype == 'terminal' then
      local mode = vim.fn.mode()
      if mode:find('[vV\22]') or scrolled_up(win) then
        return
      end
      vim.cmd.startinsert()
    end
  end)
end

local function readable_file(path)
  if type(path) ~= 'string' or path == '' or path:find('\0', 1, true) or path:find('[\r\n]') then
    return nil
  end
  local abs = vim.fn.fnamemodify(path, ':p')
  if abs == '' or abs:find('\0', 1, true) then
    return nil
  end
  if vim.fn.filereadable(abs) ~= 1 or vim.fn.isdirectory(abs) == 1 then
    return nil
  end
  return abs
end

function M.file_ref(path, first, last)
  local abs = readable_file(path)
  if not abs then
    return nil
  end
  local rel = vim.fs.relpath(vim.fn.getcwd(), abs)
  local shown = (type(rel) == 'string' and rel ~= '' and not rel:match('^%.%.%/')) and rel or abs
  local body = shown
  if shown:find('[%s\'"]') then
    body = '"' .. shown:gsub('"', '\\"') .. '"'
  end
  local ref = '@' .. body
  local a = tonumber(first)
  local b = tonumber(last)
  if a and b and a > 0 and b > 0 then
    if a > b then
      a, b = b, a
    end
    ref = a == b and (ref .. ':' .. a) or (ref .. ':' .. a .. '-' .. b)
  end
  return ref
end

function M.live_session()
  local session = M.sessions[M.active]
  if session and not session.exited and session.job and session.job > 0 then
    return session, M.active
  end
  local ids = vim.tbl_keys(M.sessions)
  table.sort(ids)
  for _, id in ipairs(ids) do
    local candidate = M.sessions[id]
    if candidate and not candidate.exited and candidate.job and candidate.job > 0 then
      return candidate, id
    end
  end
end

function M.focus_active()
  local session, id = M.live_session()
  if not session then
    vim.notify('No active chat to add to', vim.log.levels.WARN)
    return nil
  end
  M.show(id)
  return session
end

function M.send(text)
  if type(text) ~= 'string' or text == '' or text:find('\0', 1, true) then
    return false
  end
  text = text:gsub('\r', '')
  M.last_sent = text
  local session = M.focus_active()
  if not session or not session.job or session.job <= 0 then
    return false
  end
  vim.api.nvim_chan_send(session.job, text)
  return true
end

function M.attach_files(paths)
  local refs = {}
  for _, path in ipairs(type(paths) == 'table' and paths or {}) do
    local ref = M.file_ref(path)
    if ref then
      refs[#refs + 1] = ref
    end
  end
  if #refs == 0 then
    vim.notify('No file to add to chat', vim.log.levels.WARN)
    return false
  end
  return M.send(table.concat(refs, ' ') .. ' ')
end

function M.current_range(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  local mode = vim.fn.mode()
  local first, last
  if mode:find('[vV\22]') then
    first = vim.fn.line('v')
    last = vim.fn.line('.')
  else
    first = vim.fn.line('.')
    last = first
  end
  if first > last then
    first, last = last, first
  end
  return { buf = buf, first = first, last = last }
end

function M.attach_range(buf, range)
  buf = buf or (range and range.buf) or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) then
    return false
  end
  local first = range and tonumber(range.first) or vim.fn.line('.')
  local last = range and tonumber(range.last) or first
  local path = vim.api.nvim_buf_get_name(buf)
  local abs = readable_file(path)
  if abs then
    local ref = M.file_ref(abs, first, last)
    return ref ~= nil and M.send(ref .. ' ')
  end
  local lines = vim.api.nvim_buf_get_lines(buf, math.max(0, first - 1), last, false)
  if #lines == 0 then
    vim.notify('No selection to add to chat', vim.log.levels.INFO)
    return false
  end
  return M.send('```\n' .. table.concat(lines, '\n') .. '\n```\n')
end

function M.attach_selection()
  return M.attach_range(vim.api.nvim_get_current_buf(), M.current_range())
end

function M.attach_current_file()
  return M.attach_files({ vim.api.nvim_buf_get_name(0) })
end

local function disable_jumplist(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  -- Ctrl+O jumplist navigation does not apply to the agents sidebar; leave
  -- terminal mode unmapped so agent CLIs (e.g. Claude Code) still get ^O.
  vim.keymap.set({ 'n', 'x', 's', 'o' }, '<C-o>', function() end, {
    buffer = buf,
    silent = true,
    nowait = true,
    desc = 'Disable Ctrl+O in chat',
  })
end

-- Show an existing session, creating the sidebar split if needed.
function M.show(id)
  local session = M.sessions[id]
  if not session then
    return
  end
  if session.exited or not vim.api.nvim_buf_is_valid(session.buf) then
    M.close(id)
    return
  end
  if not valid_win() then
    vim.cmd('keepjumps botright vsplit')
    M.win = vim.api.nvim_get_current_win()
  end
  vim.api.nvim_set_current_win(M.win)
  vim.api.nvim_win_set_buf(M.win, session.buf)
  vim.api.nvim_win_call(M.win, function()
    vim.cmd('clearjumps')
  end)
  disable_jumplist(session.buf)
  wrap_resize(function()
    vim.api.nvim_win_set_width(M.win, M.fullscreen and vim.o.columns or width())
    vim.wo[M.win].winfixwidth = not M.fullscreen
  end)
  -- TUIs (Cursor Agent input box) break when wrap reflows their cells.
  vim.wo[M.win].wrap = false
  vim.wo[M.win].linebreak = false
  vim.wo[M.win].list = false
  vim.wo[M.win].cursorline = false
  vim.wo[M.win].number = false
  vim.wo[M.win].relativenumber = false
  vim.wo[M.win].signcolumn = 'no'
  vim.wo[M.win].foldcolumn = '0'
  vim.wo[M.win].statuscolumn = ''
  vim.wo[M.win].winhighlight = ''
  vim.wo[M.win].fillchars = 'eob: '
  M.active = id
  vim.cmd('redrawstatus')
  if vim.bo[session.buf].buftype == 'terminal' then
    clear_visual()
    vim.cmd.startinsert()
  end
end

local function argv_for(cli, id, restoring)
  if restoring and persist_id(id) then
    return cli.resume(id), cli.start(nil)
  end
  return cli.start(id), cli.start(nil)
end

-- Start a new CLI as an argv list (not a shell string) so the command is not interpolated.
function M.new(name, opts)
  opts = opts or {}
  local cli = CLIS[name]
  if not cli then
    vim.notify('Unknown chat CLI: ' .. tostring(name), vim.log.levels.ERROR)
    return
  end
  if vim.fn.executable(cli.bin) == 0 then
    vim.notify(cli.bin .. ' is not on PATH', vim.log.levels.ERROR)
    return
  end
  local restoring = persist_id(opts.uuid)
  local uuid = restoring and opts.uuid or nil
  if not uuid and cli.allocate then
    uuid = cli.allocate()
  end
  next_id = next_id + 1
  local id = next_id
  local buf = vim.api.nvim_create_buf(false, true)
  vim.b[buf].chat_id = id
  vim.bo[buf].bufhidden = 'hide'
  local session = {
    buf = buf,
    name = name,
    uuid = uuid,
    label = opts.label or (cli.prefix .. id),
    capture_baseline = (not restoring and cli.baseline) and cli.baseline(vim.fn.getcwd()) or nil,
  }
  M.sessions[id] = session
  M.show(id)
  local resume_argv, fresh_argv = argv_for(cli, uuid, restoring)
  -- Defer past TermClose: wiping the current terminal in on_exit fails (E937)
  -- and used to leave a stuck "(exited)" tab that close could not retry.
  local function finish()
    session.exited = true
    if shutting_down() then
      return
    end
    M.close(id)
  end
  local function on_exit()
    vim.defer_fn(finish, 20)
  end
  vim.api.nvim_create_autocmd('TermClose', {
    buffer = buf,
    once = true,
    callback = function()
      vim.defer_fn(finish, 20)
    end,
  })
  session.job = vim.fn.jobstart(resume_argv, {
    term = true,
    cwd = vim.fn.getcwd(),
    env = M.term_env(),
    clear_env = true,
    on_exit = on_exit,
  })
  if session.job <= 0 and persist_id(uuid) then
    session.uuid = nil
    uuid = nil
    vim.notify('Could not resume ' .. cli.bin .. '; starting a new session', vim.log.levels.WARN)
    session.job = vim.fn.jobstart(fresh_argv, {
      term = true,
      cwd = vim.fn.getcwd(),
      env = M.term_env(),
      clear_env = true,
      on_exit = on_exit,
    })
  end
  if session.job <= 0 then
    session.exited = true
    vim.notify('Could not start ' .. cli.bin, vim.log.levels.ERROR)
  elseif cli.capture and not persist_id(session.uuid) then
    capture_after_start(id, cli.capture)
  end
  -- Esc stays in terminal mode and is forwarded to the CLI (stop generation, and so on).
  vim.keymap.set('t', '<Esc>', function()
    if not session.exited then
      vim.api.nvim_chan_send(session.job, '\27')
    end
  end, { buffer = buf, nowait = true, desc = 'Send Escape to agent' })
  vim.keymap.set('n', '<CR>', function()
    if not session.exited and vim.bo[buf].buftype == 'terminal' then
      vim.cmd.startinsert()
    end
  end, { buffer = buf, desc = 'Focus agent input' })
  vim.cmd.startinsert()
  persist()
end

function M.select(opts)
  return require('modules.agents.picker').open(opts)
end

-- Hide the chat pane without closing the underlying sessions.
function M.hide()
  if valid_win() then
    pcall(vim.api.nvim_win_close, M.win, false)
  end
  M.win = nil
  M.fullscreen = false
end

function M.apply_width()
  if not valid_win() then
    return
  end
  local target = M.fullscreen and vim.o.columns or width()
  local fix = not M.fullscreen
  if vim.wo[M.win].winfixwidth == fix and vim.api.nvim_win_get_width(M.win) == target then
    return
  end
  wrap_resize(function()
    vim.wo[M.win].winfixwidth = fix
    vim.api.nvim_win_set_width(M.win, target)
  end)
end

function M.toggle_fullscreen()
  if not valid_win() then
    return false
  end
  M.fullscreen = not M.fullscreen
  M.apply_width()
  return M.fullscreen
end

-- Toggle this CLI's pane: hide if it is already showing, else focus or start it.
function M.toggle(name)
  if valid_win() and M.sessions[M.active] and M.sessions[M.active].name == name then
    M.hide()
    return
  end
  for _, id in ipairs(vim.tbl_keys(M.sessions)) do
    local s = M.sessions[id]
    if s and s.name == name and not s.exited then
      M.show(id)
      return
    end
  end
  M.new(name)
end

-- Stop the job, delete the buffer, and show another session or close the pane.
-- Switch away before wiping: deleting the current terminal often fails and
-- used to drop the session while the "(exited)" tab stayed on screen.
function M.close(id)
  if shutting_down() then
    return
  end
  local session = M.sessions[id]
  local buf = buf_for(id)
  if session then
    M.sessions[id] = nil
    if session.job then
      pcall(vim.fn.jobstop, session.job)
    end
    session.exited = true
  elseif not buf then
    return
  end
  if M.active == id then
    M.active = nil
  end
  pcall(vim.cmd.stopinsert)

  local ids = vim.tbl_keys(M.sessions)
  table.sort(ids)
  if #ids > 0 then
    local showing = valid_win() and buf and vim.api.nvim_win_get_buf(M.win) == buf
    if showing or not M.sessions[M.active] then
      M.show(ids[#ids])
    end
  else
    M.active = nil
    if valid_win() and #vim.api.nvim_list_wins() > 1 then
      pcall(vim.api.nvim_win_close, M.win, false)
    end
    M.win = nil
  end

  if buf and vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  persist()
end

vim.api.nvim_create_autocmd('VimResized', {
  callback = function()
    M.apply_width()
  end,
})
do
  local ok, settings = pcall(require, 'modules.settings')
  if ok and settings.bind_panel_resize then
    panel_resize = settings.bind_panel_resize({
      key = 'agent_width',
      get_win = function()
        return M.win
      end,
      apply = M.apply_width,
      is_fullscreen = function()
        return M.fullscreen
      end,
    })
  end
end
vim.api.nvim_create_autocmd({ 'WinEnter', 'BufEnter' }, {
  callback = function(ev)
    local win = vim.api.nvim_get_current_win()
    local ok, cfg = pcall(vim.api.nvim_win_get_config, win)
    if ok and type(cfg) == 'table' and cfg.relative ~= '' then
      return
    end
    if M.is_chat(ev.buf) then
      focus_input(win, ev.buf)
    end
  end,
})
vim.api.nvim_create_user_command('AddSelectionToChat', M.attach_selection, {})
vim.api.nvim_create_user_command('AddFileToChat', M.attach_current_file, {})
vim.api.nvim_create_user_command('AgentSelect', M.select, {})
vim.api.nvim_create_user_command('AgentFullscreen', function()
  M.toggle_fullscreen()
end, {})
for _, name in ipairs(M.order) do
  vim.api.nvim_create_user_command(CLIS[name].command, function()
    M.toggle(name)
  end, {})
end
return M
