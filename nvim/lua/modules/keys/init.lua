-- Global keymaps. Leader mappings use Space; Ctrl shortcuts also work in terminal chat panes.

local map = function(mode, key, fn, desc)
  vim.keymap.set(mode, key, fn, { desc = desc })
end

local function fzf_open_tab()
  return require('modules.tabs').open_from_fzf
end

local function find_project_files()
  require('fzf-lua').files({ actions = { ['enter'] = fzf_open_tab() } })
end

local function find_project_text()
  require('fzf-lua').live_grep({ actions = { ['enter'] = fzf_open_tab() } })
end

map({ 'n', 'i' }, '<D-p>', find_project_files, 'Find project files')
map('n', '<leader>ff', find_project_files, 'Find files')
map('n', '<leader>fr', function()
  require('fzf-lua').oldfiles({ actions = { ['enter'] = fzf_open_tab() } })
end, 'Recent files')
map('n', '<leader>fg', find_project_text, 'Search project text')
map('n', '<leader>th', '<Cmd>SetupThemes<CR>', 'Themes')
map('n', '<leader>fb', function()
  require('fzf-lua').buffers()
end, 'Find open buffer')
map('n', '<leader>e', function()
  require('modules.sidebar').toggle_files()
end, 'Toggle file tree')
map('n', '<leader>ac', '<cmd>Codex<cr>', 'Codex chat')
map('n', '<leader>au', '<cmd>CursorAgent<cr>', 'Cursor Agent chat')
map('n', '<leader>al', '<cmd>Claude<cr>', 'Claude chat')
map('n', '<leader>ao', '<cmd>OpenCode<cr>', 'OpenCode chat')
map('n', '<leader>aa', '<cmd>Antigravity<cr>', 'Antigravity chat')
map('n', '<leader>xx', '<cmd>Trouble diagnostics toggle<cr>', 'Project diagnostics')
map('n', '<leader>xd', vim.diagnostic.open_float, 'Line diagnostics')
local function git_in_editor(cmd)
  return function()
    require('modules.tabs').focus()
    vim.cmd(cmd)
  end
end

map('n', '<leader>gs', git_in_editor('Git ++curwin'), 'Git status')
map('n', '<leader>gb', git_in_editor('Git ++curwin blame'), 'Git blame')
map('n', '<leader>gl', git_in_editor('Git ++curwin log --oneline'), 'Git history')
map('n', '<leader>gd', git_in_editor('Gdiffsplit'), 'Git diff')
map('n', '<leader>gp', function()
  require('gitsigns').preview_hunk()
end, 'Preview Git hunk')
map('n', '<leader>hs', function()
  require('gitsigns').stage_hunk()
end, 'Stage hunk')
map('n', '<leader>f', function()
  require('conform').format({ async = true, lsp_format = 'fallback' })
end, 'Format buffer')
map('n', '<leader>w', '<cmd>write<cr>', 'Save')
for _, key in ipairs({ '<C-/>', '<C-_>' }) do
  vim.keymap.set('n', key, 'gcc', { remap = true, desc = 'Toggle comment line' })
  vim.keymap.set('x', key, 'gc', { remap = true, desc = 'Toggle comment selection' })
  vim.keymap.set('i', key, '<C-o>gcc', { remap = true, desc = 'Toggle comment line' })
end
map('t', '<Esc><Esc>', '<C-\\><C-n>', 'Leave terminal input')

require('modules.hscroll')

-- Warp and Terminal.app forward only vertical wheel and keep Shift+wheel.
-- Option/Ctrl + vertical wheel is the gesture that actually arrives.
local horiz_keys = {
  '<ScrollWheelLeft>',
  '<ScrollWheelRight>',
  '<A-ScrollWheelUp>',
  '<A-ScrollWheelDown>',
  '<C-ScrollWheelUp>',
  '<C-ScrollWheelDown>',
  '<A-ScrollWheelLeft>',
  '<A-ScrollWheelRight>',
  '<C-ScrollWheelLeft>',
  '<C-ScrollWheelRight>',
}
local horiz_dir = {
  ['<ScrollWheelLeft>'] = -1,
  ['<ScrollWheelRight>'] = 1,
  ['<A-ScrollWheelUp>'] = -1,
  ['<A-ScrollWheelDown>'] = 1,
  ['<C-ScrollWheelUp>'] = -1,
  ['<C-ScrollWheelDown>'] = 1,
  ['<A-ScrollWheelLeft>'] = -1,
  ['<A-ScrollWheelRight>'] = 1,
  ['<C-ScrollWheelLeft>'] = -1,
  ['<C-ScrollWheelRight>'] = 1,
}
local prefixes = { '', '2-', '3-', '4-' }
for _, prefix in ipairs(prefixes) do
  for _, key in ipairs(horiz_keys) do
    local lhs = '<' .. prefix .. key:sub(2)
    vim.keymap.set({ 'n', 'v', 'x', 's', 'i' }, lhs, function()
      require('modules.hscroll').scroll(horiz_dir[key])
    end, { silent = true, desc = 'Scroll sideways' })
  end
end

-- Let Neovim handle the click first, then differentiate regular clicks from
-- drag/multi-click selections so selecting text in chat terminals stays intact.
-- Winbar clicks have no buffer line and must keep their own tab actions.
vim.keymap.set({ 'n', 'i', 'x', 's' }, '<LeftMouse>', function()
  local pos = vim.fn.getmousepos()
  if pos.winid ~= 0 then
    local ok, crumb = pcall(require, 'modules.breadcrumb')
    if ok and crumb.is_button_click then
      local hit, target_buf = crumb.is_button_click(pos)
      if hit then
        vim.schedule(function()
          crumb.toggle_diff(target_buf)
        end)
        return '<Ignore>'
      end
    end
  end
  local agents = package.loaded['modules.agents']
  if agents and agents.on_mouse_press then
    agents.on_mouse_press(pos, false)
  end
  return '<LeftMouse>'
end, { expr = true, desc = 'Focus clicked pane' })

for _, click in ipairs({ '<2-LeftMouse>', '<3-LeftMouse>', '<4-LeftMouse>' }) do
  vim.keymap.set({ 'n', 'i', 'x', 's' }, click, function()
    local agents = package.loaded['modules.agents']
    if agents and agents.on_mouse_press then
      agents.on_mouse_press(vim.fn.getmousepos(), true)
    end
    return click
  end, { expr = true, desc = 'Track multi-click selection' })
end

for _, drag in ipairs({ '<LeftDrag>', '<2-LeftDrag>', '<3-LeftDrag>', '<4-LeftDrag>' }) do
  vim.keymap.set({ 'n', 'i', 'x', 's' }, drag, function()
    local agents = package.loaded['modules.agents']
    if agents and agents.on_mouse_drag then
      agents.on_mouse_drag(vim.fn.getmousepos())
    end
    return drag
  end, { expr = true, desc = 'Track drag selection' })
end

for _, release in ipairs({ '<LeftRelease>', '<2-LeftRelease>', '<3-LeftRelease>', '<4-LeftRelease>' }) do
  vim.keymap.set({ 'n', 'i', 'x', 's' }, release, function()
    local agents = package.loaded['modules.agents']
    if agents and agents.on_mouse_release then
      agents.on_mouse_release(vim.fn.getmousepos())
    end
    return release
  end, { expr = true, desc = 'Smart focus on mouse release' })
end

for _, key in ipairs({ 'h', 'j', 'k', 'l' }) do
  map('n', '<C-' .. key .. '>', '<C-w>' .. key, 'Focus window')
end

map('n', '<F5>', function()
  require('dap').continue()
end, 'Debug continue/start')
map('n', '<F10>', function()
  require('dap').step_over()
end, 'Debug step over')
map('n', '<F11>', function()
  require('dap').step_into()
end, 'Debug step into')
map('n', '<F12>', function()
  require('dap').step_out()
end, 'Debug step out')
map('n', '<leader>db', function()
  require('dap').toggle_breakpoint()
end, 'Toggle breakpoint')
map('n', '<leader>du', function()
  require('dapui').toggle()
end, 'Toggle debugger UI')
map('n', '<leader>dq', function()
  require('dap').terminate()
end, 'Stop debugging')

-- Commands so the same actions work from normal, insert, and terminal mappings.
vim.api.nvim_create_user_command('ProjectCloseTab', function()
  require('modules.tabs').close()
end, {})
vim.api.nvim_create_user_command('PaneNewTab', function()
  require('modules.tabs').new_context()
end, {})
vim.api.nvim_create_user_command('PaneSave', function()
  require('modules.tabs').save()
end, {})
vim.api.nvim_create_user_command('FindProjectFiles', find_project_files, {})
vim.api.nvim_create_user_command('FindProjectText', find_project_text, {})
vim.api.nvim_create_user_command('GitChanges', function()
  require('modules.sidebar').git()
end, {})
vim.api.nvim_create_user_command('SidebarFilesToggle', function()
  require('modules.sidebar').toggle_files()
end, {})
vim.api.nvim_create_user_command('SidebarHideLeft', function()
  require('modules.sidebar').toggle_hide()
end, {})
vim.api.nvim_create_user_command('SidebarHideRight', function()
  local agents = require('modules.agents')
  if agents.win and vim.api.nvim_win_is_valid(agents.win) then
    agents.hide()
  else
    local _, id = agents.live_session()
    if id then
      agents.show(id)
    end
  end
end, {})
vim.api.nvim_create_user_command('SidebarHideBoth', function()
  require('modules.sidebar').hide_both()
end, {})
vim.api.nvim_create_user_command('SetupSettings', function()
  require('modules.sidebar').settings()
end, {})
vim.api.nvim_create_user_command('SetupThemes', function()
  require('modules.sidebar').themes()
end, {})
vim.api.nvim_create_user_command('SetupExtensions', function()
  require('modules.sidebar').extensions()
end, {})
vim.api.nvim_create_user_command('CommandPalette', function()
  require('modules.palette').open()
end, {})
vim.api.nvim_create_user_command('ContextMenu', function()
  require('modules.context_menu').current()
end, {})

local shortcuts = {
  ['<C-s>'] = { 'PaneSave', 'Save editor file' },
  ['<C-b>'] = { 'SidebarFilesToggle', 'Toggle file tree' },
  ['<C-S-[>'] = { 'SidebarHideLeft', 'Hide or show the left sidebar' },
  ['<C-S-]>'] = { 'SidebarHideRight', 'Hide or show the right sidebar' },
  ['<C-g>'] = { 'GitChanges', 'Show Git changes' },
  ['<C-,>'] = { 'SetupSettings', 'Open Settings' },
  ['<C-S-p>'] = { 'CommandPalette', 'Command palette' },
  ['<C-p>'] = { 'FindProjectFiles', 'Find project files' },
  ['<C-f>'] = { 'FindProjectText', 'Search project text' },
  ['<C-t>'] = { 'PaneNewTab', 'New editor or chat tab' },
  ['<C-w>'] = { 'ProjectCloseTab', 'Close current editor or chat tab' },
  ['<C-q>'] = { 'SessionQuit', 'Quit Neovim' },
  ['<C-]>'] = { 'AgentSelect', 'Choose a chat CLI' },
}
for key, binding in pairs(shortcuts) do
  map({ 'n', 'i' }, key, '<Cmd>' .. binding[1] .. '<CR>', binding[2])
  -- Leave terminal-input mode first so the command runs in the editor.
  map('t', key, '<C-\\><C-n><Cmd>' .. binding[1] .. '<CR>', binding[2])
end
map('n', '<leader>p', '<Cmd>CommandPalette<CR>', 'Command palette')
map({ 'n', 'v' }, '<leader>as', function()
  require('modules.agents').attach_selection()
end, 'Add selection to chat')
map({ 'n', 'i', 'v' }, '<D-v>', function()
  require('modules.images').paste_key()
end, 'Paste image or file into chat')
map('n', '<S-F10>', '<Cmd>ContextMenu<CR>', 'Context menu')

-- Ctrl+W is remapped above, so splits use leader instead of the window-command prefix.
map('n', '<leader>ws', '<Cmd>split<CR>', 'Split window below')
map('n', '<leader>wv', '<Cmd>vsplit<CR>', 'Split window right')

require('modules.tabs')
require('modules.home')
require('modules.breadcrumb')
require('modules.context_menu')
require('modules.icons')
