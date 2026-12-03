local MiniTest = require('mini.test')
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

T['defaults include sidebar_width and agent_width'] = function()
  local settings = require('modules.settings')
  eq(settings.defaults.sidebar_width, 20)
  eq(settings.defaults.agent_width, 28)
end

T['panel_width clamps percentage between 10 and 80'] = function()
  local settings = require('modules.settings')
  local prev_cols = vim.o.columns
  vim.o.columns = 100
  local prev = settings.get().agent_width

  eq(settings.set('agent_width', 5), true)
  eq(settings.panel_width('agent_width', 28), 10)

  eq(settings.set('agent_width', 95), true)
  eq(settings.panel_width('agent_width', 28), 80)

  eq(settings.set('agent_width', 40), true)
  eq(settings.panel_width('agent_width', 28), 40)

  settings.set('agent_width', prev)
  vim.o.columns = prev_cols
end

T['apply ignores non-table entries in package.loaded'] = function()
  local settings = require('modules.settings')
  local saved_sidebar = package.loaded['modules.sidebar']
  local saved_tabs = package.loaded['modules.tabs']
  package.loaded['modules.sidebar'] = 1
  package.loaded['modules.tabs'] = true
  local ok = pcall(settings.apply)
  package.loaded['modules.sidebar'] = saved_sidebar
  package.loaded['modules.tabs'] = saved_tabs
  eq(ok, true)
end

T['set persists and reset restores default value'] = function()
  local settings = require('modules.settings')
  local prev = settings.get().indent
  eq(settings.set('indent', 4), true)
  eq(settings.get().indent, 4)
  eq(settings.reset('indent'), true)
  eq(settings.get().indent, settings.defaults.indent)
  settings.set('indent', prev)
end

return T
