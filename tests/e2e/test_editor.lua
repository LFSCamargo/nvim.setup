local MiniTest = require('mini.test')
local H = require('tests.helpers')
local eq = H.eq

local ws
local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      ws = H.make_workspace()
    end,
    post_once = function()
      child.stop()
      if ws then
        ws.cleanup()
      end
    end,
    pre_case = function()
      H.start_child(child, ws)
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T['insert, undo, and leader+w save to disk'] = function()
  local file = ws.repo .. '/edited_e2e.txt'
  child.o.cmdheight = 2
  child.lua("require('modules.tabs').open(...)", { file })
  child.type_keys('i', 'Hello Neovim', '<Esc>')
  eq(child.api.nvim_buf_get_lines(0, 0, -1, false), { 'Hello Neovim' })

  child.type_keys('u')
  eq(child.api.nvim_buf_get_lines(0, 0, -1, false), { '' })

  child.type_keys('i', 'Saved text', '<Esc>')
  child.type_keys(' ', 'w')
  H.wait_for(function()
    return child.bo.modified == false
  end, 'buffer saved via leader+w')
  eq(vim.fn.readfile(file), { 'Saved text' })
end

T['Ctrl+P reuses existing editor window and existing file tab'] = function()
  child.lua(
    [[
    local path = ...
    vim.api.nvim_create_user_command('FindProjectFiles', function()
      require('modules.tabs').open_from_fzf({ path })
    end, { force = true })
    require('modules.tabs').new()
  ]],
    { ws.repo .. '/new.txt' }
  )
  local count_non_floating = [[
    (function()
      local n = 0
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.api.nvim_win_get_config(w).relative == '' then
          n = n + 1
        end
      end
      return n
    end)()
  ]]
  local wins_before = child.lua_get(count_non_floating)

  child.type_keys('<C-p>')
  eq(child.lua_get("vim.api.nvim_buf_get_name(0):find('new.txt', 1, true) ~= nil"), true)
  eq(child.lua_get(count_non_floating), wins_before)

  child.type_keys('<C-p>')
  local count = child.lua_get([[
    (function()
      local n = 0
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_get_name(b):find('new.txt', 1, true) and require('modules.tabs').editor_buf(b) then
          n = n + 1
        end
      end
      return n
    end)()
  ]])
  eq(count, 1)
end

T['deleted-on-disk tab click and :q switch cleanly without E211'] = function()
  local f_del = ws.repo .. '/del_e2e.ts'
  local f_keep = ws.repo .. '/keep_e2e.ts'
  vim.fn.writefile({ 'export const a = 1' }, f_del)
  vim.fn.writefile({ 'export const b = 2' }, f_keep)

  child.lua(
    [[
    local tabs = require('modules.tabs')
    tabs.open(...)
  ]],
    { f_del }
  )
  local b_del = child.api.nvim_get_current_buf()
  child.lua("require('modules.tabs').open(...)", { f_keep })
  vim.uv.fs_unlink(f_del)

  child.v.errmsg = ''
  child.cmd('q')
  eq(child.lua_get('vim.api.nvim_win_get_buf(require("modules.tabs").editor_win())'), b_del)
  eq(child.v.errmsg:find('E211', 1, true) == nil, true)
  eq(child.v.errmsg:find('E5108', 1, true) == nil, true)
end

return T
