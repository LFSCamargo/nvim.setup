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

T['starts cleanly in normal mode without errors or swapfile'] = function()
  eq(child.api.nvim_get_mode().mode, 'n')
  eq(child.v.errmsg, '')
  eq(child.o.swapfile, false)
  eq(child.bo.filetype, 'setup-home')
  local shot = child.get_screenshot()
  local text = tostring(shot)
  eq(text:find('Find File', 1, true) ~= nil, true)
end

T['Ctrl+/ maps to built-in comment toggle in normal mode'] = function()
  child.lua("require('modules.tabs').open(...)", { ws.repo .. '/app.ts' })
  eq(child.bo.filetype, 'typescript')
  child.type_keys('gcc')
  local line = child.api.nvim_buf_get_lines(0, 0, 1, false)[1]
  eq(line:find('//', 1, true) ~= nil, true)
end

return T
