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

T['Git sidebar detects modified, untracked, and deleted files and opens diff'] = function()
  child.type_keys('<C-g>')
  H.wait_for(function()
    return child.lua_get([[
      (function()
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local b = vim.api.nvim_win_get_buf(w)
          if vim.bo[b].filetype == 'git-changes' then
            local text = table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\n')
            return text:find('changed file.txt', 1, true) ~= nil
              and text:find('deleted.txt', 1, true) ~= nil
              and text:find('new.txt', 1, true) ~= nil
          end
        end
        return false
      end)()
    ]])
  end, 'git sidebar status list')

  local has_subpanes = child.lua_get([[
    (function()
      local composer, log = false, false
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local ft = vim.bo[vim.api.nvim_win_get_buf(w)].filetype
        if ft == 'git-composer' then composer = true end
        if ft == 'git-log' then log = true end
      end
      return composer and log
    end)()
  ]])
  eq(has_subpanes, true)

  -- Focus changed file.txt and press d to open read-only diff in editor pane.
  child.lua([[
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local b = vim.api.nvim_win_get_buf(w)
      if vim.bo[b].filetype == 'git-changes' then
        vim.api.nvim_set_current_win(w)
        for i, line in ipairs(vim.api.nvim_buf_get_lines(b, 0, -1, false)) do
          if line:find('changed file.txt', 1, true) then
            vim.api.nvim_win_set_cursor(w, { i, 0 })
            return
          end
        end
      end
    end
  ]])
  child.type_keys('d')
  H.wait_for(function()
    return child.lua_get("require('modules.diff').active()")
  end, 'diff view active')
  H.wait_for(function()
    return child.lua_get([[
      (function()
        local b = require('modules.diff').buffer()
        local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
        return #lines > 1 and not (lines[2] or ''):find('Loading', 1, true)
      end)()
    ]])
  end, 'diff content loaded')

  local diff_ok = child.lua_get([[
    (function()
      local b = require('modules.diff').buffer()
      local text = table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\n')
      return text:find('changed file.txt', 1, true) ~= nil and text:find('+after', 1, true) ~= nil
    end)()
  ]])
  eq(diff_ok, true)

  child.lua("require('modules.sidebar').close_diff()")
  eq(child.lua_get("require('modules.diff').active()"), false)
end

T['Git sidebar stages and unstages files cleanly'] = function()
  child.type_keys('<C-g>')
  H.wait_for(function()
    return child.lua_get([[
      (function()
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local b = vim.api.nvim_win_get_buf(w)
          if vim.bo[b].filetype == 'git-changes' then
            local text = table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\n')
            return text:find('new.txt', 1, true) ~= nil
          end
        end
        return false
      end)()
    ]])
  end, 'new.txt listed in git sidebar')

  child.lua([[
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local b = vim.api.nvim_win_get_buf(w)
      if vim.bo[b].filetype == 'git-changes' then
        vim.api.nvim_set_current_win(w)
        for i, line in ipairs(vim.api.nvim_buf_get_lines(b, 0, -1, false)) do
          if line:find('new.txt', 1, true) then
            vim.api.nvim_win_set_cursor(w, { i, 0 })
            return
          end
        end
      end
    end
  ]])
  child.type_keys('s')
  H.wait_for(function()
    return child.lua_get([[
      (function()
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local b = vim.api.nvim_win_get_buf(w)
          if vim.bo[b].filetype == 'git-changes' then
            local text = table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\n')
            return text:find('Staged Changes  (1)', 1, true) ~= nil
          end
        end
        return false
      end)()
    ]])
  end, 'new.txt staged')

  child.type_keys('U')
  H.wait_for(function()
    return child.lua_get([[
      (function()
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local b = vim.api.nvim_win_get_buf(w)
          if vim.bo[b].filetype == 'git-changes' then
            local text = table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\n')
            return text:find('Staged Changes  (0)', 1, true) ~= nil
          end
        end
        return false
      end)()
    ]])
  end, 'all changes unstaged')
end

return T
