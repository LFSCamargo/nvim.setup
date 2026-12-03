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

T['breadcrumb diff toggle switches between editable file and read-only git diff'] = function()
  child.lua("require('modules.tabs').open(...)", { ws.repo .. '/changed file.txt' })
  local file_buf = child.api.nvim_get_current_buf()
  local win = child.api.nvim_get_current_win()

  child.lua("require('modules.breadcrumb').render()")
  child.cmd('redraw')

  local shot = child.get_screenshot()
  eq(tostring(shot):find('changed file.txt', 1, true) ~= nil, true)
  eq(tostring(shot):find('±', 1, true) ~= nil, true)

  local clicked = child.lua_get(
    [[
    (function(w)
      local crumb = require('modules.breadcrumb')
      local start_col = crumb.button_bounds(w)
      local pos = vim.fn.win_screenpos(w)
      return crumb.handle_click({
        winid = w,
        screenrow = pos[1] + 1,
        screencol = pos[2] + start_col,
        line = 1,
        column = 1,
      })
    end)(...)
  ]],
    { win }
  )
  eq(clicked, true)
  H.wait_for(function()
    return child.lua_get("require('modules.diff').active()")
  end, 'diff active from breadcrumb click')

  H.wait_for(function()
    return child.lua_get([[
      (function()
        local b = require('modules.diff').buffer()
        local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
        return #lines > 1 and not (lines[2] or ''):find('Loading', 1, true)
      end)()
    ]])
  end, 'diff content loaded')

  child.lua(
    [[
    (function(w)
      local crumb = require('modules.breadcrumb')
      local start_col = crumb.button_bounds(w)
      local pos = vim.fn.win_screenpos(w)
      crumb.handle_click({
        winid = w,
        screenrow = pos[1] + 1,
        screencol = pos[2] + start_col,
        line = 1,
        column = 1,
      })
    end)(...)
  ]],
    { win }
  )
  eq(child.lua_get("require('modules.diff').active()"), false)
  eq(child.api.nvim_win_get_buf(win), file_buf)
end

return T
