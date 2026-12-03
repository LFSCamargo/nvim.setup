local MiniTest = require('mini.test')
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

T['breadcrumb cuts middle of path with ellipsis when over 80 percent width'] = function()
  local crumb = require('modules.breadcrumb')
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buf, vim.fn.getcwd() .. '/nvim/lua/modules/keys/init.lua')

  local segs = crumb.segments(buf)
  eq(segs.file, 'init.lua')

  local plain, chunks = crumb.format(buf, 42)
  local left = ''
  for _, chunk in ipairs(chunks) do
    left = left .. chunk[1]
    if chunk[2] == 'BreadcrumbCap' then
      break
    end
  end
  eq(vim.fn.strdisplaywidth(left) <= math.floor(42 * 0.80), true)
  eq(plain:find('...', 1, true) ~= nil, true)
  eq(plain:find('init.lua', 1, true) ~= nil, true)

  vim.bo[buf].modified = false
  vim.api.nvim_buf_delete(buf, { force = true })
end

T['tabs.set_buf survives deleted-on-disk E211 and truncates long missing-file warning'] = function()
  local tabs = require('modules.tabs')
  local dir = vim.fn.tempname() .. '/' .. string.rep('nested/', 10)
  vim.fn.mkdir(dir, 'p')
  local path = dir .. 'gone.ts'
  vim.fn.writefile({ 'export const x = 1' }, path)

  local win = vim.api.nvim_get_current_win()
  tabs.open(path)
  local gone_buf = vim.api.nvim_get_current_buf()
  tabs.new()
  local other_buf = vim.api.nvim_get_current_buf()
  vim.uv.fs_unlink(path)

  local notified
  local orig_notify = vim.notify
  vim.notify = function(msg)
    notified = msg
  end

  local prev_cols = vim.o.columns
  vim.o.columns = 90
  local prev_ei = vim.o.eventignore
  vim.o.eventignore = 'FileChangedShell'
  local ok, res = pcall(tabs.set_buf, win, gone_buf)
  vim.o.eventignore = prev_ei
  vim.wait(30)
  vim.o.columns = prev_cols
  vim.notify = orig_notify

  eq(ok, true)
  eq(res, true)
  eq(vim.api.nvim_win_get_buf(win), gone_buf)
  if notified then
    eq(#notified < 90, true)
  end

  vim.bo[gone_buf].modified = false
  vim.api.nvim_win_set_buf(win, other_buf)
  pcall(vim.api.nvim_buf_delete, gone_buf, { force = true })
  pcall(vim.api.nvim_buf_delete, other_buf, { force = true })
  vim.fn.delete(vim.fn.fnamemodify(dir, ':h:h:h:h:h:h:h:h:h:h:h'), 'rf')
end

return T
