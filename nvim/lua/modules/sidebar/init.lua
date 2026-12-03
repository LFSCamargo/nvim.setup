-- Files/Git sidebar. Git runs asynchronously so navigation stays responsive.
local M = { view = 'files', generation = 0 }
local api = vim.api
local git_buf, git_win, composer_buf, composer_win, log_buf, log_win, root, rows, log_rows
local groups = { staged = {}, unstaged = {}, history = {} }
local expanded = { staged = true, unstaged = true }
local render_id = 0
local current_branch = 'Git'
local hidden_view = nil
local highlights = api.nvim_create_namespace('GitChanges')
local composer_marks = api.nvim_create_namespace('GitComposer')

require('modules.sidebar.tree')

local panel_resize

function M.width()
  local ok, settings = pcall(require, 'modules.settings')
  if ok and settings.panel_width then
    return settings.panel_width('sidebar_width', 20)
  end
  return math.max(1, math.floor(vim.o.columns * 20 / 100))
end

function M.apply_width()
  if git_win and api.nvim_win_is_valid(git_win) then
    local target = M.width()
    if api.nvim_win_get_width(git_win) == target then
      return
    end
    local function set()
      pcall(api.nvim_win_set_width, git_win, target)
    end
    if panel_resize then
      panel_resize.wrap(set)
    else
      set()
    end
  end
end

function M.file_icon(path)
  return require('modules.icons').file_icon(path)
end

function M.tree_icons()
  return require('modules.icons').tree_icons()
end

function M.tree_setup()
  return require('modules.sidebar.tree').setup(M.width)
end

function M.log_height()
  return math.max(3, math.floor(vim.o.lines * 0.30))
end

local function valid(win)
  return win and api.nvim_win_is_valid(win)
end

local function close_git()
  if valid(log_win) then
    api.nvim_win_close(log_win, true)
  end
  if valid(composer_win) then
    api.nvim_win_close(composer_win, true)
  end
  if valid(git_win) then
    api.nvim_win_close(git_win, true)
  end
  composer_win, git_win, log_win = nil, nil, nil
end

local function paint(lines)
  if not git_buf or not api.nvim_buf_is_valid(git_buf) then
    return
  end
  require('modules.shared.buffer').replace(git_buf, lines)
end

local function paint_log(lines)
  if not log_buf or not api.nvim_buf_is_valid(log_buf) then
    return
  end
  require('modules.shared.buffer').replace(log_buf, lines)
end

local function run(args, callback, opts)
  local sysopts = { text = false }
  if opts then
    for key, value in pairs(opts) do
      sysopts[key] = value
    end
  end
  local ok, err = pcall(vim.system, args, sysopts, function(result)
    vim.schedule(function()
      callback(result)
    end)
  end)
  if not ok then
    vim.schedule(function()
      callback({ code = 1, stderr = tostring(err) })
    end)
  end
end

local function git_notify(result, fallback)
  vim.notify('Git: ' .. (result.stderr or fallback):gsub('[\r\n]+', ' '), vim.log.levels.ERROR)
end

local function change_highlight(status)
  if status:find('D', 1, true) then
    return 'GitChangeDeleted'
  end
  if status:find('A', 1, true) or status == '?' then
    return 'GitChangeAdded'
  end
  return 'GitChangeModified'
end

local function git_paths(entry)
  local paths = {}
  for _, rel in ipairs({ entry.path, entry.old }) do
    if type(rel) == 'string' and rel ~= '' and not rel:find('[\r\n]') then
      paths[#paths + 1] = rel
    end
  end
  return paths
end

local function with_paths(args, paths)
  if #paths == 0 then
    return nil
  end
  for _, path in ipairs(paths) do
    args[#args + 1] = path
  end
  return args
end

local function after_git(generation, result, fallback)
  if result and result.code ~= 0 then
    git_notify(result, fallback)
  end
  if generation == M.generation and M.view == 'git' then
    M.refresh()
  end
end

local function message_text()
  if not composer_buf or not api.nvim_buf_is_valid(composer_buf) then
    return ''
  end
  return vim.trim(table.concat(api.nvim_buf_get_lines(composer_buf, 0, -1, false), '\n')):gsub('\0', '')
end

local function paint_composer_placeholder()
  if not composer_buf or not api.nvim_buf_is_valid(composer_buf) then
    return
  end
  api.nvim_buf_clear_namespace(composer_buf, composer_marks, 0, -1)
  api.nvim_buf_set_extmark(composer_buf, composer_marks, 0, 0, {
    virt_lines = { { { ' ', 'Normal' } } },
    virt_lines_above = true,
  })
  require('modules.shared.buffer').show_top_spacing(composer_buf)
  local lines = api.nvim_buf_get_lines(composer_buf, 0, -1, false)
  if #lines == 1 and lines[1] == '' then
    local short = current_branch:match('^([^%s%.]+)') or 'HEAD'
    api.nvim_buf_set_extmark(composer_buf, composer_marks, 0, 0, {
      virt_text = { { 'Message (Ctrl+Enter to commit on ' .. short:gsub('[%c]', ' ') .. ')', 'Comment' } },
      virt_text_pos = 'overlay',
    })
  end
end

local function focus_composer(insert)
  if not valid(composer_win) then
    return
  end
  api.nvim_set_current_win(composer_win)
  if insert then
    vim.schedule(function()
      if valid(composer_win) then
        api.nvim_set_current_win(composer_win)
        vim.cmd.startinsert()
      end
    end)
  end
end

local function focus_list()
  if valid(git_win) then
    api.nvim_set_current_win(git_win)
  end
end

local function focus_log()
  if valid(log_win) then
    api.nvim_set_current_win(log_win)
  end
end

local function change_index(entry)
  if not entry or not entry.path or not root then
    return
  end
  local args = with_paths(
    entry.group == 'staged' and { 'git', '-C', root, 'restore', '--staged', '--' } or { 'git', '-C', root, 'add', '--' },
    git_paths(entry)
  )
  if not args then
    return
  end
  local generation = M.generation
  run(args, function(result)
    after_git(generation, result, 'command failed')
  end)
end

local function stage_all()
  if not root or #groups.unstaged == 0 then
    return
  end
  local generation = M.generation
  run({ 'git', '-C', root, 'add', '--all', '--' }, function(result)
    after_git(generation, result, 'stage all failed')
  end)
end

local function unstage_all()
  if not root or #groups.staged == 0 then
    return
  end
  local generation = M.generation
  run({ 'git', '-C', root, 'restore', '--staged', '--', '.' }, function(result)
    after_git(generation, result, 'unstage all failed')
  end)
end

local function revert_entry(entry, opts)
  if not entry or not entry.path or not root then
    return
  end
  local paths = git_paths(entry)
  if #paths == 0 then
    return
  end
  if not (opts and opts.confirmed) then
    local prompt = entry.status == '?' and ('Delete untracked file "' .. entry.path .. '"?')
      or ('Revert "' .. entry.path .. '"?')
    if vim.fn.confirm(prompt, '&Yes\n&No', 2) ~= 1 then
      return
    end
  end
  local generation = M.generation
  local args
  if entry.group == 'staged' then
    args = with_paths({ 'git', '-C', root, 'restore', '--source=HEAD', '--staged', '--worktree', '--' }, paths)
  elseif entry.status == '?' then
    args = with_paths({ 'git', '-C', root, 'clean', '-f', '--' }, paths)
  else
    args = with_paths({ 'git', '-C', root, 'restore', '--worktree', '--' }, paths)
  end
  if args then
    run(args, function(result)
      after_git(generation, result, 'revert failed')
    end)
  end
end

local function revert_all()
  if not root or #groups.unstaged == 0 then
    return
  end
  if vim.fn.confirm('Revert all unstaged changes?', '&Yes\n&No', 2) ~= 1 then
    return
  end
  local generation = M.generation
  local tracked, untracked = {}, {}
  for _, entry in ipairs(groups.unstaged) do
    for _, path in ipairs(git_paths(entry)) do
      if entry.status == '?' then
        untracked[#untracked + 1] = path
      else
        tracked[#tracked + 1] = path
      end
    end
  end
  local function finish(result)
    after_git(generation, result, 'revert all failed')
  end
  local function clean_untracked(previous)
    if previous and previous.code ~= 0 then
      finish(previous)
      return
    end
    if #untracked == 0 then
      finish(previous)
      return
    end
    run(with_paths({ 'git', '-C', root, 'clean', '-f', '--' }, untracked), finish)
  end
  if #tracked == 0 then
    clean_untracked()
    return
  end
  run(with_paths({ 'git', '-C', root, 'restore', '--worktree', '--' }, tracked), clean_untracked)
end

local function commit()
  if not root then
    return
  end
  local message = message_text()
  if message == '' then
    vim.notify('Type a commit message first', vim.log.levels.WARN)
    focus_composer(true)
    return
  end
  local generation = M.generation
  local function do_commit()
    run({ 'git', '-C', root, 'commit', '-F', '-' }, function(result)
      if result.code ~= 0 then
        git_notify(result, 'commit failed')
      else
        if composer_buf and api.nvim_buf_is_valid(composer_buf) then
          api.nvim_buf_set_lines(composer_buf, 0, -1, false, { '' })
          paint_composer_placeholder()
        end
      end
      if generation == M.generation and M.view == 'git' then
        M.refresh()
      end
    end, { text = true, stdin = message })
  end
  run({ 'git', '-C', root, 'diff', '--cached', '--quiet' }, function(result)
    if generation ~= M.generation or M.view ~= 'git' then
      return
    end
    if result.code == 1 then
      do_commit()
      return
    end
    if result.code ~= 0 then
      git_notify(result, 'commit failed')
      return
    end
    if #groups.unstaged == 0 then
      vim.notify('No changes to commit', vim.log.levels.WARN)
      return
    end
    if vim.fn.confirm('No staged changes. Stage all and commit?', '&Yes\n&No', 2) ~= 1 then
      return
    end
    run({ 'git', '-C', root, 'add', '--all', '--' }, function(add_result)
      if generation ~= M.generation or M.view ~= 'git' then
        return
      end
      if add_result.code ~= 0 then
        git_notify(add_result, 'stage all failed')
        return
      end
      do_commit()
    end)
  end)
end

local function push_origin()
  if not root then
    return
  end
  local generation = M.generation
  run({ 'git', '-C', root, 'rev-parse', '--abbrev-ref', 'HEAD' }, function(head)
    if generation ~= M.generation or M.view ~= 'git' then
      return
    end
    local branch = vim.trim(head.stdout or ''):gsub('[%c]', '')
    if head.code ~= 0 or branch == '' or branch == 'HEAD' then
      vim.notify('Cannot push: no branch', vim.log.levels.WARN)
      return
    end
    local function finish(result, label)
      if result.code ~= 0 then
        git_notify(result, label)
        return
      end
      vim.notify(('Pushed %s'):format(branch), vim.log.levels.INFO)
      if generation == M.generation and M.view == 'git' then
        M.refresh()
      end
    end
    run({ 'git', '-C', root, 'rev-parse', '--abbrev-ref', '@{u}' }, function(upstream)
      if generation ~= M.generation or M.view ~= 'git' then
        return
      end
      local cmd = upstream.code ~= 0 and { 'git', '-C', root, 'push', '-u', 'origin', branch }
        or { 'git', '-C', root, 'push', 'origin', branch }
      run(cmd, function(result)
        finish(result, 'push failed')
      end)
    end)
  end, { text = true })
end

local function open_file(entry)
  if entry.status == 'D' then
    vim.notify('This file was deleted; use Space g s to inspect its diff')
    return
  end
  if not root or type(entry.path) ~= 'string' or entry.path == '' or entry.path:find('[\r\n]') then
    return
  end
  local path = vim.fs.normalize(root .. '/' .. entry.path)
  local base = vim.fs.normalize(root)
  if path ~= base and path:sub(1, #base + 1) ~= base .. '/' then
    return
  end
  local target = require('modules.tabs').focus()
  if not target then
    return
  end
  vim.cmd('edit ' .. vim.fn.fnameescape(path))
end

function M.check_diff(entry)
  if not root then
    return
  end
  if not entry or not entry.path then
    entry = groups.staged[1] or groups.unstaged[1]
  end
  if not entry then
    vim.notify('No changed files to show', vim.log.levels.INFO)
    return
  end
  if require('modules.diff').open(root, entry) then
    M.render(current_branch, M.generation)
  end
end

function M.close_diff()
  require('modules.diff').close()
  if M.view == 'git' then
    M.render(current_branch, M.generation)
  end
end

local function show_commit(hash)
  if not root or type(hash) ~= 'string' or not hash:match('^%x+$') or #hash < 7 or #hash > 40 then
    return
  end
  local tabs = require('modules.tabs')
  local target = tabs.focus()
  if not target then
    return
  end
  run({ 'git', '-C', root, 'show', '--stat', '--format=medium', hash }, function(result)
    if result.code ~= 0 then
      git_notify(result, 'could not show commit')
      return
    end
    if not api.nvim_win_is_valid(target) then
      target = tabs.focus()
      if not target then
        return
      end
    end
    local buf = api.nvim_create_buf(true, true)
    vim.bo[buf].buftype = 'nofile'
    vim.bo[buf].bufhidden = 'hide'
    vim.bo[buf].filetype = 'git'
    pcall(api.nvim_buf_set_name, buf, 'git://show/' .. hash)
    api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(result.stdout or '', '\n', { plain = true }))
    vim.bo[buf].modifiable = false
    api.nvim_set_current_win(target)
    api.nvim_win_set_buf(target, buf)
  end, { text = true })
end

local function selected(line)
  return rows and rows[line or api.nvim_win_get_cursor(0)[1]]
end

local function selected_log(line)
  return log_rows and log_rows[line or api.nvim_win_get_cursor(0)[1]]
end

function M.context_menu(kind, line, pos)
  local menu = require('modules.context_menu')
  local entry = kind == 'log' and selected_log(line) or selected(line)
  local items = {}
  if kind == 'composer' then
    items = {
      {
        label = 'Edit commit message',
        run = function()
          focus_composer(true)
        end,
      },
      { label = 'Commit staged changes', run = commit },
      {
        label = 'Push',
        run = function()
          push_origin()
        end,
      },
    }
  elseif entry and entry.kind == 'log' and entry.hash then
    items = {
      {
        label = 'Show commit',
        run = function()
          show_commit(entry.hash)
        end,
      },
      {
        label = 'Copy commit hash',
        run = function()
          vim.fn.setreg('+', entry.hash)
        end,
      },
    }
  elseif entry and entry.path then
    items = {
      {
        label = 'Check Diff',
        run = function()
          M.check_diff(entry)
        end,
      },
      {
        label = 'Open file',
        run = function()
          open_file(entry)
        end,
      },
      {
        label = 'Add file to chat',
        run = function()
          if not root or type(entry.path) ~= 'string' or entry.path == '' or entry.path:find('[\r\n]') then
            return
          end
          local path = vim.fs.normalize(root .. '/' .. entry.path)
          local base = vim.fs.normalize(root)
          if path ~= base and path:sub(1, #base + 1) ~= base .. '/' then
            return
          end
          require('modules.agents').attach_files({ path })
        end,
      },
      {
        label = 'Copy relative path',
        run = function()
          vim.fn.setreg('+', entry.path)
        end,
      },
    }
    if entry.group == 'staged' then
      table.insert(items, 3, {
        label = 'Unstage file',
        run = function()
          change_index(entry)
        end,
      })
    else
      table.insert(items, 3, {
        label = 'Stage file',
        run = function()
          change_index(entry)
        end,
      })
      items[#items + 1] = {
        label = 'Revert file',
        run = function()
          revert_entry(entry)
        end,
      }
    end
  elseif entry and entry.kind == 'section' then
    items = {
      {
        label = 'Expand / collapse',
        run = function()
          expanded[entry.group] = not expanded[entry.group]
          M.render(current_branch, M.generation)
        end,
      },
      {
        label = entry.group == 'staged' and 'Unstage all' or 'Stage all',
        run = entry.group == 'staged' and unstage_all or stage_all,
      },
      { label = 'Refresh changes', run = M.refresh },
    }
  else
    items = {
      {
        label = 'Check Diff',
        run = function()
          M.check_diff()
        end,
      },
      { label = 'Refresh changes', run = M.refresh },
      {
        label = 'Edit commit message',
        run = function()
          focus_composer(true)
        end,
      },
      { label = 'Commit staged changes', run = commit },
      {
        label = 'Push',
        run = function()
          push_origin()
        end,
      },
    }
  end
  return menu.show(items, pos)
end

local function context_mouse(kind, expected_win)
  local mouse = vim.fn.getmousepos()
  if mouse.winid ~= expected_win or mouse.line < 1 then
    return
  end
  local pos = { row = mouse.screenrow, col = mouse.screencol }
  M.context_menu(kind, mouse.line, pos)
end

local function activate(entry, action)
  if not entry then
    return
  end
  if entry.kind == 'commit' or action == 'commit' then
    commit()
    return
  end
  if entry.kind == 'check_diff' or entry.kind == 'close_diff' then
    if entry.kind == 'close_diff' then
      M.close_diff()
    else
      M.check_diff(selected())
    end
    return
  end
  if entry.kind == 'push' then
    push_origin()
    return
  end
  if entry.kind == 'bulk' then
    if action == 'revert' or (entry.group == 'unstaged' and action == 'revert_all') then
      revert_all()
    elseif entry.group == 'staged' then
      unstage_all()
    else
      stage_all()
    end
    return
  end
  if entry.kind == 'log' then
    if entry.hash then
      show_commit(entry.hash)
    end
    return
  end
  if not entry.path then
    expanded[entry.group] = not expanded[entry.group]
    M.render(current_branch, M.generation)
    return
  end
  if action == 'revert' then
    revert_entry(entry)
    return
  end
  if action == 'index' or action == true then
    change_index(entry)
    return
  end
  if require('modules.diff').active() then
    M.check_diff(entry)
  else
    open_file(entry)
  end
end

local function click_action(entry, col)
  if not entry then
    return
  end
  if entry.kind == 'commit' then
    activate(entry)
    return
  end
  if entry.kind == 'check_diff' or entry.kind == 'close_diff' or entry.kind == 'push' then
    activate(entry)
    return
  end
  if entry.kind == 'bulk' then
    activate(entry, (entry.revert_col and col >= entry.revert_col) and 'revert' or nil)
    return
  end
  if entry.path then
    if entry.revert_col and col >= entry.revert_col then
      activate(entry, 'revert')
    elseif col <= 4 then
      activate(entry, 'index')
    else
      activate(entry)
    end
    return
  end
  activate(entry)
end

function M.render_log()
  if M.view ~= 'git' or not log_buf or not api.nvim_buf_is_valid(log_buf) then
    return
  end
  log_rows = {}
  local items = groups.history or {}
  local lines = { ('  COMMITS  (%d)'):format(#items), '  Enter show  Tab files' }
  if #items == 0 then
    lines[#lines + 1] = '     No commits'
  else
    for i, entry in ipairs(items) do
      lines[#lines + 1] = ' ' .. entry.text
      log_rows[i + 2] = entry
    end
  end
  paint_log(lines)
  api.nvim_buf_clear_namespace(log_buf, highlights, 0, -1)
  api.nvim_buf_add_highlight(log_buf, highlights, 'GitButton', 0, 0, -1)
  api.nvim_buf_add_highlight(log_buf, highlights, 'GitHelp', 1, 0, -1)
  for i, entry in ipairs(items) do
    api.nvim_buf_add_highlight(log_buf, highlights, entry.hash and 'GitButton' or 'GitHelp', i + 1, 0, -1)
  end
end

function M.render(branch, generation)
  if generation ~= M.generation or M.view ~= 'git' then
    return
  end
  current_branch = branch
  render_id = render_id + 1
  local rendering = render_id
  rows = {}
  rows[3] = { kind = 'commit' }
  rows[4] = { kind = 'check_diff' }
  local safe_branch = branch:gsub('[%c]', ' ')
  local header = {
    '',
    '  ' .. safe_branch,
    '  [Commit]  Ctrl+Enter',
    '  [Check Diff]',
    '  [Push]',
  }
  rows[5] = { kind = 'push' }
  if require('modules.diff').active() then
    header[#header + 1] = '  [Close Diff]'
    rows[#header] = { kind = 'close_diff' }
  end
  header[#header + 1] = '  d diff  P push  s/u  x revert  i message'
  header[#header + 1] = ''
  paint(header)
  api.nvim_buf_clear_namespace(git_buf, highlights, 0, -1)
  for line, entry in pairs(rows) do
    if
      line <= #header
      and (entry.kind == 'commit' or entry.kind == 'check_diff' or entry.kind == 'push' or entry.kind == 'close_diff')
    then
      api.nvim_buf_add_highlight(git_buf, highlights, 'GitButton', line - 1, 0, -1)
    end
  end
  api.nvim_buf_add_highlight(git_buf, highlights, 'GitHelp', #header - 2, 0, -1)
  paint_composer_placeholder()
  M.render_log()
  local section, file_index, emitted_header, emitted_bulk, line_count = 1, 1, false, false, #header
  local names = { 'staged', 'unstaged' }
  local function batch()
    if
      generation ~= M.generation
      or rendering ~= render_id
      or M.view ~= 'git'
      or not git_buf
      or not api.nvim_buf_is_valid(git_buf)
    then
      return
    end
    local lines, colors = {}, {}
    while section <= #names and #lines < 200 do
      local name = names[section]
      local items = groups[name] or {}
      if not emitted_header then
        lines[#lines + 1] = (' %s %s  (%d)'):format(
          expanded[name] and '▾' or '▸',
          name == 'staged' and 'Staged Changes' or 'Changes',
          #items
        )
        rows[line_count + #lines] = { kind = 'section', group = name }
        emitted_header = true
      elseif not expanded[name] then
        lines[#lines + 1] = ''
        section, file_index, emitted_header, emitted_bulk = section + 1, 1, false, false
      elseif not emitted_bulk then
        if #items == 0 then
          lines[#lines + 1] = '     No changes'
          lines[#lines + 1] = ''
          section, file_index, emitted_header, emitted_bulk = section + 1, 1, false, false
        else
          if name == 'staged' then
            lines[#lines + 1] = '   [Unstage All]'
            rows[line_count + #lines] = { kind = 'bulk', group = 'staged' }
          else
            local line = '   [Stage All]  [Revert All]'
            lines[#lines + 1] = line
            rows[line_count + #lines] =
              { kind = 'bulk', group = 'unstaged', revert_col = line:find('[Revert All]', 1, true) }
          end
          colors[#colors + 1] = { line_count + #lines - 1, 'GitButton' }
          emitted_bulk = true
        end
      elseif file_index <= #items then
        local entry = items[file_index]
        local symbol = name == 'staged' and '−' or '+'
        local icon, icon_hl = M.file_icon(entry.path)
        local safe = entry.path:gsub('[%c]', '?')
        local prefix = ('  %s  %s  '):format(symbol, entry.status)
        local line = prefix .. icon .. ' ' .. safe .. '  x'
        lines[#lines + 1] = line
        rows[line_count + #lines] = {
          path = entry.path,
          old = entry.old,
          status = entry.status,
          group = name,
          kind = 'file',
          revert_col = line:find('x$'),
        }
        local row = line_count + #lines - 1
        colors[#colors + 1] = { row, change_highlight(entry.status), 0, -1 }
        if icon_hl and icon_hl ~= '' then
          colors[#colors + 1] = { row, icon_hl, #prefix, #prefix + #icon }
        end
        file_index = file_index + 1
      else
        lines[#lines + 1] = ''
        section, file_index, emitted_header, emitted_bulk = section + 1, 1, false, false
      end
    end
    if #lines > 0 then
      vim.bo[git_buf].modifiable = true
      api.nvim_buf_set_lines(git_buf, -1, -1, false, lines)
      vim.bo[git_buf].modifiable = false
      for _, color in ipairs(colors) do
        api.nvim_buf_add_highlight(git_buf, highlights, color[2], color[1], color[3] or 0, color[4] or -1)
      end
      line_count = line_count + #lines
    end
    if section <= #names then
      vim.defer_fn(batch, 1)
    end
  end
  batch()
end

function M.refresh()
  M.generation = M.generation + 1
  local generation = M.generation
  -- Keep the existing rows clickable until the new status and log are ready.
  if not root then
    rows = {}
    paint({ '', '', '  Loading Git changes…' })
    paint_log({ '  COMMITS', '', '  Loading…' })
  end
  run({ 'git', '-C', vim.fn.getcwd(), 'rev-parse', '--show-toplevel' }, function(result)
    if generation ~= M.generation or M.view ~= 'git' then
      return
    end
    if result.code ~= 0 then
      root, rows = nil, {}
      groups = { staged = {}, unstaged = {}, history = {} }
      paint({ '', '', '  Not a Git repository' })
      paint_log({ '  COMMITS', '', '  Not a Git repository' })
      return
    end
    local next_root = (result.stdout or ''):gsub('[\r\n]+$', '')
    if root and next_root ~= root then
      root, rows = nil, {}
      groups = { staged = {}, unstaged = {}, history = {} }
      paint({ '', '', '  Loading Git changes…' })
      paint_log({ '  COMMITS', '', '  Loading…' })
    end
    local next_groups = { staged = {}, unstaged = {}, history = {} }
    run(
      { 'git', '-C', next_root, 'status', '--porcelain=v1', '-z', '--branch', '--untracked-files=all' },
      function(status)
        if generation ~= M.generation or M.view ~= 'git' then
          return
        end
        if status.code ~= 0 then
          vim.notify('Git: could not load status: ' .. (status.stderr or ''):gsub('[\r\n]+', ' '), vim.log.levels.ERROR)
          return
        end
        require('modules.sidebar.status').parse(status.stdout or '', function()
          return generation == M.generation and M.view == 'git'
        end, function(next_branch, next_groups)
          run({
            'git',
            '-C',
            next_root,
            '-c',
            'color.ui=never',
            'log',
            '--graph',
            '--oneline',
            '--decorate',
            '--no-color',
            '--max-count=40',
          }, function(log)
            if generation ~= M.generation or M.view ~= 'git' then
              return
            end
            if log.code == 0 then
              for line in (log.stdout or ''):gmatch('[^\r\n]+') do
                local safe = line:gsub('[%c]', ' ')
                next_groups.history[#next_groups.history + 1] = {
                  kind = 'log',
                  hash = safe:match('(%x%x%x%x%x%x%x+)'),
                  text = safe,
                }
              end
            end
            root, groups, current_branch = next_root, next_groups, next_branch
            M.render(current_branch, generation)
          end, { text = true })
        end)
      end
    )
  end)
end

local function close_sidebars()
  close_git()
  require('modules.settings').close()
  require('modules.themes').close()
  require('modules.extensions').close()
  require('nvim-tree.api').tree.close()
end

function M.hide()
  if M.view ~= 'hidden' then
    hidden_view = M.view
  end
  M.view = 'hidden'
  close_sidebars()
end

function M.show()
  local view = hidden_view or 'files'
  if view == 'git' then
    M.git()
  elseif view == 'settings' then
    M.settings()
  elseif view == 'themes' then
    M.themes()
  elseif view == 'extensions' then
    M.extensions()
  else
    M.files()
  end
end

function M.toggle_hide()
  if M.view == 'hidden' then
    M.show()
  else
    M.hide()
  end
end

function M.hide_both()
  M.hide()
  require('modules.agents').hide()
end

function M.files()
  M.generation = M.generation + 1
  M.view = 'files'
  close_sidebars()
  require('nvim-tree.api').tree.open({ focus = true })
end

function M.toggle_files()
  if (M.view == 'git' and valid(git_win)) or M.view == 'settings' or M.view == 'themes' or M.view == 'extensions' then
    M.files()
  else
    require('nvim-tree.api').tree.toggle()
  end
end

function M.settings()
  if M.view == 'settings' and require('modules.settings').visible() then
    require('modules.settings').focus()
    return
  end
  M.generation = M.generation + 1
  M.view = 'settings'
  close_git()
  require('modules.themes').close()
  require('modules.extensions').close()
  require('nvim-tree.api').tree.close()
  require('modules.settings').open(math.max(36, M.width()))
end

function M.extensions()
  if M.view == 'extensions' and require('modules.extensions').visible() then
    require('modules.extensions').open(math.max(40, M.width()))
    return
  end
  M.generation = M.generation + 1
  M.view = 'extensions'
  close_git()
  require('modules.settings').close()
  require('modules.themes').close()
  require('nvim-tree.api').tree.close()
  require('modules.extensions').open(math.max(40, M.width()))
end

function M.themes()
  if M.view == 'themes' and require('modules.themes').visible() then
    require('modules.themes').focus()
    return
  end
  M.generation = M.generation + 1
  M.view = 'themes'
  close_git()
  require('modules.settings').close()
  require('modules.extensions').close()
  require('nvim-tree.api').tree.close()
  require('modules.themes').open(math.max(36, M.width()))
end

local function map_buf(buf, mode, key, fn, desc)
  vim.keymap.set(mode, key, fn, { buffer = buf, silent = true, nowait = true, desc = desc })
end

local function disable_visual(buf)
  for _, key in ipairs({ 'v', 'V', '<C-v>' }) do
    map_buf(buf, 'n', key, '<Nop>', 'No visual selection in Git list')
  end
  api.nvim_create_autocmd('ModeChanged', {
    buffer = buf,
    callback = function()
      if not vim.fn.mode(1):match('^[vV\22]') then
        return
      end
      vim.schedule(function()
        if api.nvim_get_current_buf() == buf and vim.fn.mode(1):match('^[vV\22]') then
          api.nvim_feedkeys(api.nvim_replace_termcodes('<Esc>', true, false, true), 'n', false)
        end
      end)
    end,
  })
end

local function bind_list_keys()
  disable_visual(git_buf)
  map_buf(git_buf, 'n', '<CR>', function()
    activate(selected())
  end, 'Open file or toggle')
  map_buf(git_buf, 'n', 'd', function()
    M.check_diff(selected())
  end, 'Check diff in editor')
  map_buf(git_buf, 'n', 's', function()
    local entry = selected()
    if entry and entry.path and entry.group == 'unstaged' then
      change_index(entry)
    elseif entry and not entry.path and entry.group == 'unstaged' then
      stage_all()
    end
  end, 'Stage')
  map_buf(git_buf, 'n', 'S', stage_all, 'Stage all')
  map_buf(git_buf, 'n', 'u', function()
    local entry = selected()
    if entry and entry.path and entry.group == 'staged' then
      change_index(entry)
    elseif entry and not entry.path and entry.group == 'staged' then
      unstage_all()
    end
  end, 'Unstage')
  map_buf(git_buf, 'n', 'U', unstage_all, 'Unstage all')
  map_buf(git_buf, 'n', 'x', function()
    local entry = selected()
    if entry and entry.path then
      revert_entry(entry)
    elseif entry and entry.group == 'unstaged' then
      revert_all()
    end
  end, 'Revert')
  map_buf(git_buf, 'n', 'X', revert_all, 'Revert all')
  map_buf(git_buf, 'n', 'C', commit, 'Commit')
  map_buf(git_buf, 'n', '<C-CR>', commit, 'Commit')
  map_buf(git_buf, 'n', 'P', function()
    push_origin()
  end, 'Push')
  map_buf(git_buf, 'n', 'i', function()
    focus_composer(true)
  end, 'Edit commit message')
  map_buf(git_buf, 'n', '<Tab>', focus_log, 'Focus commit log')
  map_buf(git_buf, 'n', 'r', M.refresh, 'Refresh')
  map_buf(git_buf, 'n', 'q', M.files, 'Files sidebar')
  map_buf(git_buf, 'n', '<RightMouse>', function()
    context_mouse(nil, git_win)
  end, 'Git context menu')
  vim.keymap.set('n', '<LeftMouse>', function()
    local pos = vim.fn.getmousepos()
    if pos.winid == git_win and pos.line > 0 then
      local entry = selected(pos.line)
      vim.schedule(function()
        if valid(git_win) and M.view == 'git' then
          click_action(entry, pos.column)
        end
      end)
    end
    return '<LeftMouse>'
  end, { buffer = git_buf, expr = true, silent = true, desc = 'Activate Git item' })
end

local function bind_log_keys()
  disable_visual(log_buf)
  map_buf(log_buf, 'n', '<CR>', function()
    activate(selected_log())
  end, 'Show commit')
  map_buf(log_buf, 'n', 'i', function()
    focus_composer(true)
  end, 'Edit commit message')
  map_buf(log_buf, 'n', '<Tab>', function()
    focus_composer(false)
  end, 'Focus commit message')
  map_buf(log_buf, 'n', 'C', commit, 'Commit')
  map_buf(log_buf, 'n', '<C-CR>', commit, 'Commit')
  map_buf(log_buf, 'n', 'r', M.refresh, 'Refresh')
  map_buf(log_buf, 'n', 'q', M.files, 'Files sidebar')
  map_buf(log_buf, 'n', '<RightMouse>', function()
    context_mouse('log', log_win)
  end, 'Commit context menu')
  vim.keymap.set('n', '<LeftMouse>', function()
    local pos = vim.fn.getmousepos()
    if pos.winid == log_win and pos.line > 0 then
      local entry = selected_log(pos.line)
      vim.schedule(function()
        if valid(log_win) and M.view == 'git' then
          activate(entry)
        end
      end)
    end
    return '<LeftMouse>'
  end, { buffer = log_buf, expr = true, silent = true, desc = 'Show commit' })
end

local function bind_composer_keys()
  map_buf(composer_buf, { 'n', 'i' }, '<C-CR>', commit, 'Commit')
  map_buf(composer_buf, 'n', 'C', commit, 'Commit')
  map_buf(composer_buf, 'n', '<Tab>', focus_list, 'Git file list')
  map_buf(composer_buf, 'n', 'q', M.files, 'Files sidebar')
  map_buf(composer_buf, 'n', 'r', M.refresh, 'Refresh')
  map_buf(composer_buf, 'n', '<RightMouse>', function()
    context_mouse('composer', composer_win)
  end, 'Commit context menu')
  api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    buffer = composer_buf,
    callback = paint_composer_placeholder,
  })
end

local function configure_side(win, buf, ft)
  api.nvim_win_set_buf(win, buf)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = ft
  vim.wo[win].winfixwidth = true
  vim.wo[win].wrap = false
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = 'no'
  api.nvim_win_call(win, function()
    vim.opt_local.fillchars:append({ eob = ' ' })
  end)
end

local function apply_log_height()
  if valid(log_win) then
    api.nvim_win_set_height(log_win, M.log_height())
  end
end

local function open_composer()
  if valid(composer_win) then
    return
  end
  api.nvim_set_current_win(git_win)
  vim.cmd('aboveleft 5split')
  composer_win = api.nvim_get_current_win()
  composer_buf = api.nvim_create_buf(false, true)
  configure_side(composer_win, composer_buf, 'git-composer')
  vim.wo[composer_win].winfixheight = true
  api.nvim_win_set_height(composer_win, 5)
  vim.bo[composer_buf].modifiable = true
  bind_composer_keys()
  paint_composer_placeholder()
  api.nvim_set_current_win(git_win)
end

local function open_log()
  if valid(log_win) then
    apply_log_height()
    return
  end
  if not valid(git_win) then
    return
  end
  api.nvim_set_current_win(git_win)
  vim.cmd('belowright split')
  log_win = api.nvim_get_current_win()
  log_buf = api.nvim_create_buf(false, true)
  configure_side(log_win, log_buf, 'git-log')
  vim.wo[log_win].winfixheight = true
  apply_log_height()
  bind_log_keys()
  paint_log({ '  COMMITS', '', '  Loading…' })
  api.nvim_set_current_win(git_win)
end

local function git_side(win)
  return win == git_win or win == composer_win or win == log_win
end

function M.git()
  if M.view == 'git' and valid(git_win) then
    open_composer()
    open_log()
    api.nvim_set_current_win(git_win)
    M.refresh()
    return
  end
  M.view = 'git'
  require('modules.settings').close()
  require('modules.themes').close()
  require('modules.extensions').close()
  require('nvim-tree.api').tree.close()
  local function open_git_layout()
    vim.cmd('topleft vsplit')
    git_win = api.nvim_get_current_win()
    git_buf = api.nvim_create_buf(false, true)
    configure_side(git_win, git_buf, 'git-changes')
    pcall(api.nvim_win_set_width, git_win, M.width())
    bind_list_keys()
    open_composer()
    open_log()
  end
  if panel_resize then
    panel_resize.wrap(open_git_layout)
  else
    open_git_layout()
  end
  M.refresh()
end

local left_git
api.nvim_create_autocmd('WinLeave', {
  callback = function()
    left_git = git_side(api.nvim_get_current_win())
  end,
})
api.nvim_create_autocmd('WinEnter', {
  callback = function()
    local win = api.nvim_get_current_win()
    local ok, cfg = pcall(api.nvim_win_get_config, win)
    if ok and type(cfg) == 'table' and cfg.relative ~= '' then
      return
    end
    if
      M.view ~= 'git'
      or left_git
      or not git_side(win)
      or require('modules.diff').active()
      or require('modules.context_menu').restoring()
    then
      return
    end
    vim.defer_fn(function()
      if M.view == 'git' then
        M.refresh()
      end
    end, 20)
  end,
})

api.nvim_create_autocmd('VimResized', {
  callback = function()
    if M.view ~= 'git' then
      return
    end
    M.apply_width()
    if valid(composer_win) then
      api.nvim_win_set_height(composer_win, 5)
    end
    apply_log_height()
  end,
})

_G.SidebarFiles = function(_, _, button)
  if button == 'l' then
    M.files()
  elseif button == 'r' then
    require('modules.context_menu').sidebar_tab('files', require('modules.context_menu').mouse_position())
  end
end
_G.SidebarGit = function(_, _, button)
  if button == 'l' then
    M.git()
  elseif button == 'r' then
    require('modules.context_menu').sidebar_tab('git', require('modules.context_menu').mouse_position())
  end
end
_G.SidebarSettings = function(_, _, button)
  if button == 'l' then
    M.settings()
  elseif button == 'r' then
    require('modules.context_menu').sidebar_tab('settings', require('modules.context_menu').mouse_position())
  end
end
_G.SidebarThemes = function(_, _, button)
  if button == 'l' then
    M.themes()
  elseif button == 'r' then
    require('modules.context_menu').sidebar_tab('themes', require('modules.context_menu').mouse_position())
  end
end
_G.SidebarExtensions = function(_, _, button)
  if button == 'l' then
    M.extensions()
  elseif button == 'r' then
    require('modules.context_menu').sidebar_tab('extensions', require('modules.context_menu').mouse_position())
  end
end
_G.SidebarHideBothClick = function(_, _, button)
  if button == 'l' then
    M.hide_both()
  end
end
local function tab_highlights()
  local appearance = require('modules.appearance')
  vim.api.nvim_set_hl(0, 'SidebarTabActive', { fg = appearance.tab_ink, bg = appearance.tab_accent, bold = true })
  vim.api.nvim_set_hl(0, 'SidebarTabActiveSep', { fg = appearance.tab_accent })
  vim.api.nvim_set_hl(0, 'SidebarTabJoinSep', { fg = appearance.tab_accent })
  vim.api.nvim_set_hl(0, 'SidebarTabInactive', { fg = appearance.muted })
  vim.api.nvim_set_hl(0, 'SidebarTabInactiveSep', { fg = appearance.sep })
end
tab_highlights()
vim.api.nvim_create_autocmd('ColorScheme', { callback = tab_highlights })

function M.winbar()
  local icons = require('modules.icons').sidebar
  local items = {
    { view = 'files', click = 'SidebarFiles', icon = icons.files, label = 'Files' },
    { view = 'git', click = 'SidebarGit', icon = icons.git, label = 'Git' },
    { view = 'settings', click = 'SidebarSettings', icon = icons.settings, label = 'Settings' },
    { view = 'themes', click = 'SidebarThemes', icon = icons.themes, label = 'Themes' },
    { view = 'extensions', click = 'SidebarExtensions', icon = icons.extensions, label = 'Extensions' },
  }
  local out = {}
  for i, item in ipairs(items) do
    local active = M.view == item.view
    local last = i == #items
    if active then
      out[#out + 1] = '%#SidebarTabActive#%0@v:lua.' .. item.click .. '@ ' .. item.icon .. ' ' .. item.label .. ' %T'
    else
      out[#out + 1] = '%#SidebarTabInactive#%0@v:lua.' .. item.click .. '@ ' .. item.icon .. ' %T'
    end
    if not last then
      if active then
        out[#out + 1] = '%#SidebarTabActiveSep#'
      elseif M.view == items[i + 1].view then
        out[#out + 1] = '%#SidebarTabJoinSep#'
      else
        out[#out + 1] = '%#SidebarTabInactiveSep#'
      end
    elseif active then
      out[#out + 1] = '%#SidebarTabActiveSep#'
    end
  end
  out[#out + 1] = '%=%#WinBar#%0@v:lua.SidebarHideBothClick@ − %T%#WinBar#'
  return table.concat(out)
end

do
  local ok, settings = pcall(require, 'modules.settings')
  if ok and settings.bind_panel_resize then
    panel_resize = settings.bind_panel_resize({
      key = 'sidebar_width',
      get_win = function()
        return git_win
      end,
      apply = M.apply_width,
    })
  end
end

return M
