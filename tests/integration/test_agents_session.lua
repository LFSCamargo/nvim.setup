local MiniTest = require('mini.test')
local H = require('tests.helpers')
local eq = H.eq

local ws
local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      ws = H.make_workspace()
      H.start_child(child, ws)
    end,
    post_case = function()
      child.stop()
      if ws then
        ws.cleanup()
        ws = nil
      end
    end,
  },
})

T['codex and claude capture pending IDs using baselines and skip stale or exited chats'] = function()
  local stale_codex = '00000000-1111-4222-8333-000000000000'
  local stale_claude = '00000000-aaaa-4bbb-8ccc-000000000000'
  local fresh_codex = '12121212-3434-4565-8787-121212121212'
  local fresh_claude = '34343434-5656-4787-8989-343434343434'

  child.lua(
    [[
    local stale_codex, stale_claude = ...
    local abs = vim.fn.fnamemodify(vim.fn.getcwd(), ':p'):gsub('/$', '')
    vim.fn.writefile({ vim.json.encode({ id = stale_codex, cwd = abs }) }, vim.env.E2E_DIR .. '/codex-session-index.jsonl')
    local claude_dir = vim.env.E2E_DIR .. '/claude-projects/' .. abs:gsub('[^%w]', '-')
    vim.fn.mkdir(claude_dir, 'p')
    vim.fn.writefile({ '{}' }, claude_dir .. '/' .. stale_claude .. '.jsonl')

    local a = require('modules.agents')
    a.new('codex')
    vim.g._codex_id = a.active
    a.new('claude')
    vim.g._claude_id = a.active
    a.new('cursor')
    vim.g._exited_id = a.active
    a.sessions[vim.g._exited_id].exited = true
  ]],
    { stale_codex, stale_claude }
  )

  eq(child.lua_get("require('modules.agents').sessions[vim.g._codex_id].uuid == nil"), true)
  eq(child.lua_get("require('modules.agents').sessions[vim.g._claude_id].uuid == nil"), true)

  child.lua(
    [[
    local stale_codex, fresh_codex, fresh_claude = ...
    local abs = vim.fn.fnamemodify(vim.fn.getcwd(), ':p'):gsub('/$', '')
    vim.fn.writefile({
      vim.json.encode({ id = stale_codex, cwd = abs }),
      vim.json.encode({ id = fresh_codex, cwd = abs }),
    }, vim.env.E2E_DIR .. '/codex-session-index.jsonl')
    local claude_dir = vim.env.E2E_DIR .. '/claude-projects/' .. abs:gsub('[^%w]', '-')
    vim.fn.writefile({ '{}' }, claude_dir .. '/' .. fresh_claude .. '.jsonl')
    require('modules.session').save()
  ]],
    { stale_codex, fresh_codex, fresh_claude }
  )

  eq(child.lua_get("require('modules.agents').sessions[vim.g._codex_id].uuid"), fresh_codex)
  eq(child.lua_get("require('modules.agents').sessions[vim.g._claude_id].uuid"), fresh_claude)

  local saved = child.lua_get([[table.concat(vim.fn.readfile(require('modules.session').file()), '\n')]])
  eq(saved:find(fresh_codex, 1, true) ~= nil, true)
  eq(saved:find(fresh_claude, 1, true) ~= nil, true)
  eq(saved:find(stale_codex, 1, true) == nil, true)
  eq(saved:find(stale_claude, 1, true) == nil, true)
  eq(saved:find('cursor', 1, true) == nil, true)
end

T['AgentFullscreen toggles expand and minimize and agent_width live-resizes'] = function()
  child.lua("require('modules.agents').new('codex')")
  H.wait_for(function()
    return child.lua_get([[
      (function()
        local a = require('modules.agents')
        return a.win ~= nil and vim.api.nvim_win_is_valid(a.win)
      end)()
    ]])
  end, 'agent window open')

  local before_w = child.lua_get("vim.api.nvim_win_get_width(require('modules.agents').win)")
  child.lua("require('modules.settings').set('agent_width', 40)")
  local want_w = child.lua_get('math.floor(vim.o.columns * 40 / 100)')
  eq(want_w > before_w, true)
  eq(child.lua_get("vim.api.nvim_win_get_width(require('modules.agents').win)"), want_w)

  child.cmd('AgentFullscreen')
  eq(child.lua_get("require('modules.agents').fullscreen"), true)
  eq(child.lua_get("vim.api.nvim_win_get_width(require('modules.agents').win) > " .. want_w), true)

  child.cmd('AgentFullscreen')
  eq(child.lua_get("require('modules.agents').fullscreen"), false)
  eq(child.lua_get("vim.api.nvim_win_get_width(require('modules.agents').win)"), want_w)
end

T['opening and closing splits does not overwrite sidebar_width or agent_width'] = function()
  child.lua("require('modules.agents').new('codex')")
  child.type_keys('<C-g>')
  H.wait_for(function()
    return child.lua_get("require('modules.sidebar').view") == 'git'
  end, 'git sidebar open')

  child.lua([[
    vim.cmd('topleft vsplit')
    local temp_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_width(temp_win, 50)
    vim.cmd('redraw')
    vim.api.nvim_win_close(temp_win, true)
    vim.cmd('redraw')
  ]])
  vim.uv.sleep(30)

  eq(child.lua_get("require('modules.settings').get().sidebar_width"), 20)
  eq(child.lua_get("require('modules.settings').get().agent_width"), 28)
end

return T
