local root = vim.fn.getcwd()
vim.opt.runtimepath:prepend(root)
vim.opt.runtimepath:prepend(root .. '/nvim')
vim.opt.runtimepath:prepend(root .. '/.deps/mini.test')
package.path = table.concat({
  root .. '/?.lua',
  root .. '/?/init.lua',
  root .. '/nvim/lua/?.lua',
  root .. '/nvim/lua/?/init.lua',
  package.path,
}, ';')

local own_tmp
if not vim.env.XDG_STATE_HOME then
  own_tmp = vim.fn.tempname()
  vim.fn.mkdir(own_tmp .. '/state', 'p')
  vim.fn.mkdir(own_tmp .. '/cache', 'p')
  vim.fn.mkdir(own_tmp .. '/runtime', 'p')
  vim.env.XDG_STATE_HOME = own_tmp .. '/state'
  vim.env.XDG_CACHE_HOME = own_tmp .. '/cache'
  vim.env.XDG_RUNTIME_DIR = own_tmp .. '/runtime'
  vim.env.E2E_DIR = own_tmp
  vim.api.nvim_create_autocmd('VimLeavePre', {
    callback = function()
      pcall(vim.fn.delete, own_tmp, 'rf')
    end,
  })
end

require('mini.test').setup({
  collect = {
    find_files = function()
      local files = {}
      for _, dir in ipairs({ 'tests/unit', 'tests/integration', 'tests/e2e' }) do
        local found = vim.fn.glob(dir .. '/test_*.lua', false, true)
        table.sort(found)
        vim.list_extend(files, found)
      end
      return files
    end,
  },
})
