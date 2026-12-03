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

T['AgentSelect opens, filters in insert mode, and closes with Esc restoring editor focus'] = function()
  local editor_win = child.api.nvim_get_current_win()
  child.type_keys('<C-]>')
  H.wait_for(function()
    return child.lua_get("require('modules.agents.picker').visible()")
  end, 'picker visible')

  child.type_keys('/')
  eq(child.lua_get("require('modules.agents.picker').state().filtering"), true)
  eq(child.api.nvim_get_mode().mode, 'i')

  child.type_keys('<Esc>')
  eq(child.api.nvim_get_mode().mode, 'n')
  child.type_keys('q')
  H.wait_for(function()
    return child.lua_get("not require('modules.agents.picker').visible()")
  end, 'picker closed')
  eq(child.api.nvim_get_current_win(), editor_win)
end

T['chat normal mode Enter refocuses input and Ctrl+O stays disabled'] = function()
  child.lua("require('modules.agents').new('codex')")
  H.wait_for(function()
    local m = child.api.nvim_get_mode().mode
    return m == 't'
  end, 'chat terminal input mode')

  local chat_win = child.lua_get("require('modules.agents').win")
  local chat_buf = child.api.nvim_win_get_buf(chat_win)

  child.ensure_normal_mode()
  eq(child.api.nvim_get_mode().mode ~= 't', true)

  child.type_keys('<C-o>')
  eq(child.api.nvim_win_get_buf(chat_win), chat_buf)

  child.type_keys('<CR>')
  H.wait_for(function()
    return child.api.nvim_get_mode().mode == 't'
  end, 'Enter refocuses chat terminal input')
end

T['clicking chat pane from visual mode enters terminal mode and scrolled-up drag keeps Visual mode'] = function()
  child.lua("require('modules.agents').new('codex')")
  H.wait_for(function()
    return child.api.nvim_get_mode().mode == 't'
  end, 'chat open in terminal mode')

  local chat_win = child.lua_get("require('modules.agents').win")
  child.lua([[
    local a = require('modules.agents')
    local s = a.sessions[a.active]
    local lines = {}
    for i = 1, 60 do
      lines[i] = 'output line ' .. i
    end
    vim.bo[s.buf].modifiable = true
    vim.api.nvim_buf_set_lines(s.buf, 0, -1, false, lines)
    vim.bo[s.buf].modifiable = false
  ]])

  -- Clicking from editor Visual mode onto bottom of chat enters terminal mode.
  child.lua("require('modules.tabs').new()")
  local editor_win = child.lua_get("require('modules.tabs').editor_win()")
  child.api.nvim_set_current_win(editor_win)
  child.cmd('stopinsert')
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'hello world' })")
  child.type_keys('v')
  eq(child.api.nvim_get_mode().mode, 'v')

  local pos = child.api.nvim_win_get_position(chat_win)
  child.api.nvim_input_mouse('left', 'press', '', 0, pos[1] + 2, pos[2] + 2)
  child.api.nvim_input_mouse('left', 'release', '', 0, pos[1] + 2, pos[2] + 2)
  H.wait_for(function()
    return child.api.nvim_get_current_win() == chat_win and child.api.nvim_get_mode().mode == 't'
  end, 'click from visual mode enters chat terminal mode')

  -- Scroll up and drag-select: must stay in Visual mode without jumping back down.
  child.ensure_normal_mode()
  child.lua('vim.api.nvim_win_set_cursor(0, { 3, 0 }); vim.cmd("normal! zt")')
  local top_before = child.fn.winsaveview().topline

  child.api.nvim_input_mouse('left', 'press', '', 0, pos[1] + 2, pos[2] + 1)
  vim.uv.sleep(20)
  child.api.nvim_input_mouse('left', 'drag', '', 0, pos[1] + 2, pos[2] + 6)
  vim.uv.sleep(20)
  child.api.nvim_input_mouse('left', 'release', '', 0, pos[1] + 2, pos[2] + 6)

  H.wait_for(function()
    local m = child.api.nvim_get_mode().mode
    return m == 'v' or m == 'V' or m == '\22'
  end, 'scrolled-up drag keeps Visual mode')
  eq(child.fn.winsaveview().topline, top_before)
end

return T
