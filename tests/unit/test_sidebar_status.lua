local MiniTest = require('mini.test')
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

T['status.parse parses branch, renames, staged, unstaged, and untracked files'] = function()
  local parsed
  require('modules.sidebar.status').parse(
    '## main...origin/main [ahead 2]\0 M changed.txt\0R  new.txt\0old.txt\0?? added.txt\0',
    function()
      return true
    end,
    function(branch, groups)
      parsed = { branch = branch, groups = groups }
    end
  )
  eq(parsed.branch, 'main')
  eq(parsed.groups.staged[1].path, 'new.txt')
  eq(parsed.groups.staged[1].old, 'old.txt')
  eq(parsed.groups.unstaged[1].path, 'changed.txt')
  eq(parsed.groups.unstaged[2].path, 'added.txt')
end

T['buffer.replace updates lines and restores nomodifiable'] = function()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].modifiable = false
  eq(require('modules.shared.buffer').replace(buf, { 'alpha', 'beta' }), true)
  eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { 'alpha', 'beta' })
  eq(vim.bo[buf].modifiable, false)
  vim.api.nvim_buf_delete(buf, { force = true })
end

return T
