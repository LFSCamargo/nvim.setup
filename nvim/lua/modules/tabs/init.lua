-- Clickable winbar tabs for editor buffers and chat sessions.
-- Statusline-format clicks call the _G helpers below (Neovim's %T / @v:lua protocol).

local M = {}
local api = vim.api
local ensuring = false
local side_ft = {
  NvimTree = true,
  ['git-changes'] = true,
  ['git-composer'] = true,
  ['git-log'] = true,
  ['setup-settings'] = true,
  ['setup-themes'] = true,
  ['setup-extensions'] = true,
}
local git_editor_ft = {
  git = true,
  ['git-diff'] = true,
  fugitive = true,
  fugitiveblame = true,
  gitcommit = true,
}

local function nvim_exiting()
  if vim.v.exiting ~= vim.NIL then
    return true
  end
  local session = package.loaded['modules.session']
  if session and session.exiting then
    return true
  end
  local last = vim.fn.histget(':', -1)
  return last:match('^%s*qa!?%s*$')
    or last:match('^%s*quitall!?%s*$')
    or last:match('^%s*wqa!?%s*$')
    or last:match('^%s*wqall!?%s*$')
    or last:match('^%s*xa!?%s*$')
    or last:match('^%s*xall!?%s*$')
    or last:match('^%s*cq!?%s*$')
end

function M.editor_buf(buf)
  if not api.nvim_buf_is_valid(buf) or not vim.bo[buf].buflisted then
    return false
  end
  if require('modules.agents').is_chat(buf) then
    return false
  end
  local ft = vim.bo[buf].filetype
  if side_ft[ft] then
    return false
  end
  local bt = vim.bo[buf].buftype
  return bt == '' or git_editor_ft[ft] == true
end

local function editor_buf(buf)
  return M.editor_buf(buf)
end

local function is_side(win)
  if not api.nvim_win_is_valid(win) then
    return true
  end
  local ok, cfg = pcall(api.nvim_win_get_config, win)
  if ok and type(cfg) == 'table' and cfg.relative ~= '' then
    return true
  end
  local buf = api.nvim_win_get_buf(win)
  local ft = vim.bo[buf].filetype
  if side_ft[ft] then
    return true
  end
  local agents = require('modules.agents')
  return agents.is_chat(buf) or agents.win == win
end

local function has_editor_tab()
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if editor_buf(buf) then
      return true
    end
  end
  return false
end

local function editor_count()
  local n = 0
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if not is_side(win) then
      n = n + 1
    end
  end
  return n
end

function M.editor_win()
  local fallback
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if not is_side(win) then
      if editor_buf(api.nvim_win_get_buf(win)) then
        return win
      end
      fallback = fallback or win
    end
  end
  return fallback
end

function M.is_editor_win(win)
  win = tonumber(win) or win
  return win and win ~= 0 and api.nvim_win_is_valid(win) and not is_side(win) and editor_buf(api.nvim_win_get_buf(win))
end

function M.is_side_win(win)
  win = tonumber(win) or win
  return win and win ~= 0 and api.nvim_win_is_valid(win) and is_side(win)
end

function M.apply_scroll(win)
  local function one(w)
    if not api.nvim_win_is_valid(w) then
      return
    end
    local agents = package.loaded['modules.agents']
    local buf = api.nvim_win_get_buf(w)
    if agents and (agents.win == w or agents.is_chat(buf)) then
      vim.wo[w].wrap = false
      return
    end
    if M.is_side_win(w) then
      vim.wo[w].wrap = false
      vim.wo[w].sidescrolloff = 0
      return
    end
    if not M.is_editor_win(w) then
      return
    end
    vim.wo[w].wrap = false
    vim.wo[w].sidescrolloff = 0
    api.nvim_win_call(w, function()
      vim.opt_local.fillchars:append({ eob = ' ' })
    end)
  end
  if win then
    one(win)
    return
  end
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    one(w)
  end
end

local function next_tab(except)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if buf ~= except and editor_buf(buf) then
      return buf
    end
  end
end

local function notify_missing_file(buf)
  if not (buf and api.nvim_buf_is_valid(buf)) or vim.b[buf].missing_file_notified then
    return
  end
  vim.b[buf].missing_file_notified = true
  local name = api.nvim_buf_get_name(buf)
  local label = name ~= '' and vim.fn.fnamemodify(name, ':.') or '[No Name]'
  local prefix = 'File no longer exists on disk: '
  local limit = math.max(12, vim.o.columns - #prefix - 16)
  if vim.fn.strdisplaywidth(label) > limit then
    label = '...' .. label:sub(-(limit - 3))
  end
  vim.schedule(function()
    vim.notify(prefix .. label, vim.log.levels.WARN)
  end)
end

local pending_set_win, pending_set_buf
function M._apply_set_buf()
  api.nvim_win_set_buf(pending_set_win, pending_set_buf)
end

-- Safely show buf in win even if its file disappeared on disk (Vim:E211).
function M.set_buf(win, buf)
  if not (win and api.nvim_win_is_valid(win) and buf and api.nvim_buf_is_valid(buf)) then
    return false
  end
  pending_set_win, pending_set_buf = win, buf
  local ok, err =
    pcall(vim.cmd, { cmd = 'lua', args = { 'require("modules.tabs")._apply_set_buf()' }, mods = { silent = true } })
  pending_set_win, pending_set_buf = nil, nil
  if ok then
    return true
  end
  local msg = tostring(err or '')
  if msg:find('E211:', 1, true) and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
    notify_missing_file(buf)
    return true
  end
  error(err, 0)
end

local function recreate_editor()
  local agents = require('modules.agents')
  local chat_id = agents.active
  if agents.win and api.nvim_win_is_valid(agents.win) then
    pcall(api.nvim_win_close, agents.win, false)
    agents.win = nil
  end
  vim.cmd('keepjumps botright vnew')
  local win = api.nvim_get_current_win()
  api.nvim_win_call(win, function()
    vim.cmd('clearjumps')
  end)
  if chat_id then
    agents.show(chat_id)
  end
  if api.nvim_win_is_valid(win) then
    api.nvim_set_current_win(win)
  end
  local sidebar = package.loaded['modules.sidebar']
  if sidebar then
    for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
      local ft = vim.bo[api.nvim_win_get_buf(w)].filetype
      if
        ft == 'NvimTree'
        or ft == 'git-changes'
        or ft == 'setup-settings'
        or ft == 'setup-themes'
        or ft == 'setup-extensions'
      then
        pcall(api.nvim_win_set_width, w, sidebar.width())
        break
      end
    end
  end
  return win
end

function M.ensure()
  if nvim_exiting() then
    return M.editor_win()
  end
  if ensuring then
    vim.wait(500, function()
      return not ensuring
    end, 10)
    local win = M.editor_win()
    if win and api.nvim_win_is_valid(win) then
      if not has_editor_tab() then
        require('modules.home').show(win)
      end
      return win
    end
  end
  ensuring = true
  local ok, result = pcall(function()
    local win = M.editor_win()
    if not win or not api.nvim_win_is_valid(win) then
      win = recreate_editor()
    end
    if win and api.nvim_win_is_valid(win) and not has_editor_tab() then
      require('modules.home').show(win)
    end
    return win
  end)
  ensuring = false
  if not ok then
    error(result)
  end
  return result
end

function M.focus()
  local win = M.ensure()
  if not (win and api.nvim_win_is_valid(win)) then
    vim.wait(500, function()
      win = M.editor_win()
      return win ~= nil and api.nvim_win_is_valid(win)
    end, 10)
    win = M.ensure()
  end
  if win and api.nvim_win_is_valid(win) then
    api.nvim_set_current_win(win)
  end
  return win
end

-- Winbar clicks report the window under the mouse; fall back to the current window.
local function clicked_win()
  local win = vim.fn.getmousepos().winid
  return win ~= 0 and api.nvim_win_is_valid(win) and win or api.nvim_get_current_win()
end

-- Statusline items treat % as a control character, so escape it in labels.
local function escape(s)
  return s:gsub('%%', '%%%%'):gsub('[\r\n]', ' ')
end

-- Left-to-right /; agents use the reversed / pair.
function M.divider(solid, reverse, join)
  if join then
    return reverse and '%#PaneTabJoinSep#' or '%#PaneTabJoinSep#'
  end
  if reverse then
    return solid and '%#PaneTabActiveSep#' or '%#PaneTabSep#'
  end
  return solid and '%#PaneTabActiveSep#' or '%#PaneTabSep#'
end

-- Copy DevIcon fg onto a tab-local group so the glyph stays colorful.
local function tab_icon_hl(src)
  local kind = tostring(src or 'Normal'):gsub('[^%w]', '')
  if kind == '' then
    kind = 'Normal'
  end
  local name = 'PaneTabIcon' .. kind
  local hl = api.nvim_get_hl(0, { name = kind, link = false })
  local fg = hl.fg
  if not fg then
    fg = api.nvim_get_hl(0, { name = 'Normal', link = false }).fg
  end
  api.nvim_set_hl(0, name, { fg = fg })
  return name
end

local function tab(id, label, active, click_cb, close_cb, icon, icon_hl, close_first)
  local hl = active and 'PaneTabActive' or 'PaneTabInactive'
  local body = escape(label)
  if type(icon) == 'string' and icon ~= '' and icon ~= ' ' then
    local glyph = active and hl or tab_icon_hl(icon_hl)
    body = '%#' .. glyph .. '#' .. escape(icon) .. ' %#' .. hl .. '#' .. body
  end
  local function clickable(callback, text)
    return '%#' .. hl .. '#%' .. id .. '@v:lua.' .. callback .. '@' .. text .. '%T'
  end
  if close_first then
    return clickable(close_cb, ' × ') .. clickable(click_cb, body .. ' ')
  end
  return clickable(click_cb, ' ' .. body) .. clickable(close_cb, ' × ')
end

function M.render()
  local win = vim.g.statusline_winid
  if not win or not api.nvim_win_is_valid(win) then
    win = api.nvim_get_current_win()
  end
  local buf = api.nvim_win_get_buf(win)
  local agents = require('modules.agents')
  local out = {}
  local available = math.max(8, api.nvim_win_get_width(win) - 16)

  -- Show a window of tabs around the active one when they overflow the pane width.
  local last_active = false
  local function append(items, callback, close_cb, reverse)
    local active = 1
    for i, item in ipairs(items) do
      if item.active then
        active = i
      end
    end
    local slots = math.max(1, math.floor(available / 14))
    local first = math.max(1, math.min(active - math.floor(slots / 2), #items - slots + 1))
    local last = math.min(#items, first + slots - 1)
    local label_width = math.max(4, math.floor(available / math.max(1, last - first + 1)) - 4)
    for i = first, last do
      if i > first then
        local solid
        if reverse then
          solid = items[i].active
        else
          solid = items[i - 1].active
        end
        local join = not solid and (reverse and items[i - 1].active or not reverse and items[i].active)
        out[#out + 1] = M.divider(solid, reverse, join)
      end
      local item = items[i]
      local label = item.label
      local icon_pad = 0
      if type(item.icon) == 'string' and item.icon ~= '' and item.icon ~= ' ' then
        icon_pad = vim.fn.strdisplaywidth(item.icon) + 1
      end
      local max_label = math.max(1, label_width - icon_pad)
      if vim.fn.strdisplaywidth(label) > max_label then
        label = vim.fn.strcharpart(label, 0, math.max(1, max_label - 1)) .. '…'
      end
      out[#out + 1] = tab(item.id, label, item.active, callback, close_cb, item.icon, item.icon_hl, reverse)
    end
    last_active = items[last] and items[last].active or false
    if #items > slots then
      out[#out + 1] = M.divider(last_active and not reverse, reverse, last_active and reverse)
      out[#out + 1] = '%#PaneTabInactive#%1@v:lua.PaneTabCycle@ ‹ %T%2@v:lua.PaneTabCycle@ › %T'
      last_active = false
    end
  end

  local function add_actions(new_cb, reverse)
    if reverse then
      out[#out + 1] = '%#PaneTabInactive#%0@v:lua.' .. new_cb .. '@ + %T'
      return
    end
    if #out > 0 then
      out[#out + 1] = M.divider(last_active, false)
    end
    out[#out + 1] = '%#PaneTabInactive#%0@v:lua.' .. new_cb .. '@ + %T'
  end

  if agents.is_chat(buf) then
    local ids = vim.tbl_keys(agents.sessions)
    table.sort(ids)
    local icons = require('modules.icons')
    local items = {}
    for _, id in ipairs(ids) do
      local s = agents.sessions[id]
      if s and not s.exited and vim.api.nvim_buf_is_valid(s.buf) then
        local icon, icon_hl = icons.agent_icon(s.name)
        if icon == ' ' then
          icon, icon_hl = nil, nil
        end
        items[#items + 1] = {
          id = id,
          label = s.label,
          icon = icon,
          icon_hl = icon_hl,
          active = s.buf == buf,
        }
      end
    end
    add_actions('ChatTabNew', true)
    if #items > 0 then
      out[#out + 1] = M.divider(items[1].active, true)
    end
    append(items, 'ChatTabClick', 'ChatTabClose', true)
    return '%#WinBar#%0@v:lua.ChatPaneHideClick@ − %T%#WinBar#%=' .. table.concat(out) .. '%#WinBar#'
  elseif editor_buf(buf) then
    local items = {}
    for _, b in ipairs(api.nvim_list_bufs()) do
      if editor_buf(b) then
        local name = api.nvim_buf_get_name(b)
        local label = vim.bo[b].filetype == 'git-diff' and (vim.b[b].git_diff_label or 'Diff')
          or (name == '' and '[New]' or vim.fn.fnamemodify(name, ':t'))
        local icon, icon_hl
        if name ~= '' then
          icon, icon_hl = require('modules.icons').file_icon(name)
          if icon == ' ' then
            icon, icon_hl = nil, nil
          end
        end
        items[#items + 1] = {
          id = b,
          label = label .. (vim.bo[b].modified and ' ●' or ''),
          icon = icon,
          icon_hl = icon_hl,
          active = b == buf,
        }
      end
    end
    append(items, 'EditorTabClick', 'EditorTabClose')
    add_actions('EditorTabNew')
  end
  return table.concat(out) .. '%#WinBar#'
end

function M.new()
  M.focus()
  vim.cmd.enew()
end

-- Open a path as a mid-editor tab. Reuse an existing tab for the same file.
-- Unlike :edit, this does not replace a blank [New] buffer.
function M.open(path, loc)
  if type(path) ~= 'string' or path == '' or path:find('[\r\n]') then
    return
  end
  local ok, images = pcall(require, 'modules.images')
  if ok and images.consume(path) then
    return
  end
  local win = M.focus()
  if not win then
    return
  end
  loc = loc or {}
  local abs = vim.fn.fnamemodify(path, ':p')
  local want = vim.fs.normalize(abs)
  local buf = loc.bufnr
  if buf and not (api.nvim_buf_is_valid(buf) and editor_buf(buf)) then
    buf = nil
  end
  if not buf then
    for _, b in ipairs(api.nvim_list_bufs()) do
      if editor_buf(b) then
        local name = api.nvim_buf_get_name(b)
        if name ~= '' and vim.fs.normalize(name) == want then
          buf = b
          break
        end
      end
    end
  end
  if not buf then
    buf = vim.fn.bufadd(abs)
    if buf == 0 then
      return
    end
    vim.bo[buf].buflisted = true
  end
  api.nvim_set_current_win(win)
  M.set_buf(win, buf)
  if loc.line and loc.line > 0 then
    pcall(api.nvim_win_set_cursor, win, { loc.line, math.max(0, (loc.col or 1) - 1) })
  end
end

function M.open_from_fzf(selected, opts)
  local parse = function(sel)
    return sel, {}
  end
  local ok, fzf_path = pcall(require, 'fzf-lua.path')
  if ok then
    parse = function(sel)
      local entry = fzf_path.entry_to_file(sel, opts)
      return entry.path or entry.bufname,
        {
          bufnr = entry.bufnr,
          line = entry.line,
          col = entry.col,
        }
    end
  end
  for _, sel in ipairs(selected or {}) do
    local path, loc = parse(sel)
    M.open(path, loc)
  end
end

function M.close_editor(buf)
  if not editor_buf(buf) then
    return
  end
  if vim.bo[buf].filetype == 'git-diff' then
    require('modules.diff').close()
    return
  end
  if vim.bo[buf].modified then
    vim.notify('Save changes before closing this file (Ctrl+S)', vim.log.levels.WARN)
    return
  end
  local replacement
  for _, b in ipairs(api.nvim_list_bufs()) do
    if b ~= buf and editor_buf(b) then
      replacement = b
      break
    end
  end
  replacement = replacement or require('modules.home').buf()
  for _, win in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
      M.set_buf(win, replacement)
    end
  end
  if api.nvim_buf_is_valid(buf) then
    api.nvim_buf_delete(buf, {})
  end
  M.ensure()
end

function M.close()
  local buf = api.nvim_get_current_buf()
  local agents = require('modules.agents')
  if agents.is_chat(buf) then
    agents.close(vim.b[buf].chat_id)
    return
  end
  M.close_editor(buf)
end

-- Ctrl+T / "+" : new chat picker in the chat pane, otherwise a new editor buffer.
function M.new_context()
  if require('modules.agents').is_chat(api.nvim_get_current_buf()) then
    require('modules.agents').select()
  else
    M.new()
  end
end

function M.save()
  local win = editor_buf(api.nvim_get_current_buf()) and api.nvim_get_current_win() or M.editor_win()
  if not win then
    return
  end
  api.nvim_win_call(win, function()
    if api.nvim_buf_get_name(0) == '' then
      vim.ui.input({ prompt = 'Save file as: ', completion = 'file' }, function(path)
        if path and path ~= '' then
          local buf = api.nvim_win_get_buf(win)
          api.nvim_buf_call(buf, function()
            vim.cmd('write ' .. vim.fn.fnameescape(path))
          end)
        end
      end)
    else
      vim.cmd.write()
    end
  end)
end

_G.PaneTabCycle = function(direction, _, button)
  if button ~= 'l' then
    return
  end
  local win = clicked_win()
  local buf = api.nvim_win_get_buf(win)
  local agents = require('modules.agents')
  local ids, current = {}, 1
  local chat = agents.is_chat(buf)
  if chat then
    ids = vim.tbl_keys(agents.sessions)
    table.sort(ids)
    local live = {}
    for _, id in ipairs(ids) do
      local s = agents.sessions[id]
      if s and not s.exited and vim.api.nvim_buf_is_valid(s.buf) then
        live[#live + 1] = id
      end
    end
    ids = live
  else
    for _, b in ipairs(api.nvim_list_bufs()) do
      if editor_buf(b) then
        ids[#ids + 1] = b
      end
    end
  end
  for i, id in ipairs(ids) do
    if (chat and agents.sessions[id].buf or id) == buf then
      current = i
    end
  end
  if #ids == 0 then
    return
  end
  local id = ids[(current - 1 + (direction == 1 and -1 or 1)) % #ids + 1]
  if chat then
    agents.show(id)
  else
    api.nvim_set_current_win(win)
    M.set_buf(win, id)
  end
end

_G.EditorTabClick = function(id, _, button)
  if button == 'r' then
    require('modules.context_menu').editor_tab(id, require('modules.context_menu').mouse_position())
    return
  end
  if button ~= 'l' or not editor_buf(id) then
    return
  end
  local win = clicked_win()
  if not editor_buf(api.nvim_win_get_buf(win)) then
    win = M.editor_win() or M.ensure()
  end
  if win then
    api.nvim_set_current_win(win)
    M.set_buf(win, id)
  end
end

_G.ChatTabClick = function(id, _, button)
  if button == 'l' then
    require('modules.agents').show(id)
  elseif button == 'r' then
    require('modules.context_menu').chat_tab(id, require('modules.context_menu').mouse_position())
  end
end

_G.EditorTabNew = function(_, _, button)
  if button == 'l' then
    M.new()
  elseif button == 'r' then
    require('modules.context_menu').show({
      { label = 'New editor tab', run = M.new },
    }, require('modules.context_menu').mouse_position())
  end
end

_G.ChatTabNew = function(_, _, button)
  if button == 'l' then
    require('modules.agents').select()
  elseif button == 'r' then
    require('modules.context_menu').show({
      { label = 'New chat', run = require('modules.agents').select },
    }, require('modules.context_menu').mouse_position())
  end
end

_G.ChatPaneHideClick = function(_, _, button)
  if button == 'l' then
    require('modules.sidebar').hide_both()
  end
end

_G.PaneTabClose = function(_, _, button)
  if button == 'l' then
    api.nvim_set_current_win(clicked_win())
    M.close()
  end
end

_G.EditorTabClose = function(id, _, button)
  if button == 'l' then
    M.close_editor(id)
  elseif button == 'r' then
    require('modules.context_menu').editor_tab(id, require('modules.context_menu').mouse_position())
  end
end

_G.ChatTabClose = function(id, _, button)
  if button == 'l' then
    require('modules.agents').close(id)
  elseif button == 'r' then
    require('modules.context_menu').chat_tab(id, require('modules.context_menu').mouse_position())
  end
end

local function highlights()
  local appearance = require('modules.appearance')
  api.nvim_set_hl(0, 'WinBar', { fg = appearance.muted })
  api.nvim_set_hl(0, 'WinBarNC', { fg = appearance.sep })
  api.nvim_set_hl(0, 'PaneTabActive', { fg = appearance.tab_ink, bg = appearance.tab_accent, bold = true })
  api.nvim_set_hl(0, 'PaneTabActiveSep', { fg = appearance.tab_accent })
  api.nvim_set_hl(0, 'PaneTabJoinSep', { fg = appearance.tab_accent })
  api.nvim_set_hl(0, 'PaneTabInactive', { fg = appearance.muted })
  api.nvim_set_hl(0, 'PaneTabSep', { fg = appearance.sep })
  api.nvim_set_hl(0, 'WinSeparator', { fg = appearance.sep })
  api.nvim_set_hl(0, 'VertSplit', { fg = appearance.sep })
end
highlights()
vim.opt.fillchars:append({ vert = '│' })
api.nvim_create_autocmd('ColorScheme', { callback = highlights })
api.nvim_create_autocmd('User', {
  pattern = { 'LazyLoad', 'VeryLazy' },
  callback = function()
    vim.schedule(highlights)
  end,
})
api.nvim_create_autocmd('VimEnter', {
  callback = function()
    vim.defer_fn(highlights, 120)
    vim.defer_fn(highlights, 1100)
  end,
})
vim.opt.showtabline = 0
vim.opt.hidden = true

-- :q on the last mid-editor window must not destroy the pane; keep a tab there.
api.nvim_create_autocmd('QuitPre', {
  callback = function()
    if nvim_exiting() then
      return
    end
    local win = api.nvim_get_current_win()
    if is_side(win) or editor_count() ~= 1 then
      return
    end
    local buf = api.nvim_win_get_buf(win)
    if vim.bo[buf].modified then
      return
    end
    local replacement = next_tab(buf) or require('modules.home').buf()
    vim.cmd('aboveleft split')
    M.set_buf(api.nvim_get_current_win(), replacement)
    api.nvim_set_current_win(win)
  end,
})

-- Switching to a buffer whose file disappeared on disk raises Vim:E211 inside
-- nvim_win_set_buf and aborts tab operations. Keep the buffer open, warn once
-- while the file is gone, and preserve Neovim's prompt for other file changes.
api.nvim_create_autocmd('FileChangedShell', {
  callback = function(ev)
    if vim.v.fcs_reason ~= 'deleted' then
      if ev.buf and api.nvim_buf_is_valid(ev.buf) then
        vim.b[ev.buf].missing_file_notified = nil
      end
      vim.v.fcs_choice = 'ask'
      return
    end
    vim.v.fcs_choice = ''
    notify_missing_file(ev.buf)
  end,
})

api.nvim_create_autocmd({ 'BufWritePost', 'BufReadPost' }, {
  callback = function(ev)
    if ev.buf and api.nvim_buf_is_valid(ev.buf) then
      vim.b[ev.buf].missing_file_notified = nil
    end
  end,
})

api.nvim_create_autocmd('WinClosed', {
  callback = function()
    vim.schedule(function()
      if nvim_exiting() then
        return
      end
      M.ensure()
    end)
  end,
})

local function refresh()
  M.apply_scroll()
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local ok, cfg = pcall(api.nvim_win_get_config, win)
    if ok and type(cfg) == 'table' and cfg.relative ~= '' then
      -- Floating windows (menus, hovers) must not gain a winbar.
    else
      local buf = api.nvim_win_get_buf(win)
      if
        vim.bo[buf].filetype == 'NvimTree'
        or vim.bo[buf].filetype == 'git-composer'
        or vim.bo[buf].filetype == 'setup-settings'
        or vim.bo[buf].filetype == 'setup-themes'
        or vim.bo[buf].filetype == 'setup-extensions'
      then
        vim.wo[win].winbar = "%!v:lua.require'modules.sidebar'.winbar()"
      elseif vim.bo[buf].filetype == 'git-changes' or vim.bo[buf].filetype == 'git-log' then
        vim.wo[win].winbar = ''
      else
        vim.wo[win].winbar = (editor_buf(buf) or require('modules.agents').is_chat(buf))
            and "%!v:lua.require'modules.tabs'.render()"
          or ''
      end
    end
  end
  vim.cmd('redrawstatus')
end

api.nvim_create_autocmd({ 'BufEnter', 'BufWinEnter', 'WinEnter', 'BufModifiedSet', 'VimEnter', 'FileType' }, {
  callback = refresh,
})
vim.schedule(refresh)
return M
