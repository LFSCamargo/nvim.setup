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

T['editor context menu opens as floating window and closes on Esc'] = function()
  child.lua("require('modules.tabs').open(...)", { ws.repo .. '/app.ts' })
  child.type_keys('<S-F10>')
  H.wait_for(function()
    return child.lua_get("require('modules.context_menu').visible()")
  end, 'editor context menu open')

  local has_float = child.lua_get([[
    (function()
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_config(w).relative ~= '' then
          return true
        end
      end
      return false
    end)()
  ]])
  eq(has_float, true)
  eq(child.lua_get("vim.tbl_contains(require('modules.context_menu').labels(), 'Add file to chat')"), true)

  local shot = child.get_screenshot()
  eq(tostring(shot):find('Add file to chat', 1, true) ~= nil, true)

  child.type_keys('q')
  H.wait_for(function()
    return child.lua_get("not require('modules.context_menu').visible()")
  end, 'editor context menu closed')
end

T['tree context menu executes action cleanly'] = function()
  child.lua("require('modules.context_menu').tree({ type = 'file', absolute_path = ... })", { ws.repo .. '/app.ts' })
  eq(child.lua_get("vim.tbl_contains(require('modules.context_menu').labels(), 'Rename')"), true)
  child.lua([[
    local cm = require('modules.context_menu')
    for i, label in ipairs(cm.labels()) do
      if label == 'Rename' then
        cm.select(i)
        return
      end
    end
  ]])
  eq(child.g.context_tree_action, 'rename')
end

return T
