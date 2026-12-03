local MiniTest = require('mini.test')
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local function load_lsp()
  local saved = package.loaded['cmp_nvim_lsp']
  package.loaded['cmp_nvim_lsp'] = {
    default_capabilities = function()
      return {}
    end,
  }
  package.loaded['modules.lsp'] = nil
  require('modules.lsp')
  package.loaded['cmp_nvim_lsp'] = saved
end

T['rust-analyzer keeps clippy and still reports inactive-code'] = function()
  load_lsp()
  local ra = vim.lsp.config.rust_analyzer.settings['rust-analyzer']
  eq(ra.check.command, 'clippy')
  local disabled = vim.tbl_get(ra, 'diagnostics', 'disabled') or {}
  eq(vim.tbl_contains(disabled, 'inactive-code'), false)
end

T['inactive #[cfg] code is marked in the sign column, not grayed or underlined'] = function()
  load_lsp()
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
    '#[cfg(not(target_os = "macos"))]',
    'fn linux_only() {',
    '    work();',
    '}',
    'fn main() {}',
  })
  local ns = vim.api.nvim_create_namespace('test.inactive')
  vim.diagnostic.set(ns, buf, {
    {
      lnum = 1,
      col = 0,
      end_lnum = 4,
      end_col = 0,
      severity = vim.diagnostic.severity.HINT,
      code = 'inactive_code', -- what rust-analyzer actually sends
      message = 'code is inactive due to #[cfg] directives: target_os = "macos" is enabled',
      _tags = { unnecessary = true },
    },
    { lnum = 4, col = 3, end_lnum = 4, end_col = 7, severity = vim.diagnostic.severity.WARN, message = 'unused' },
  })

  local marks = vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })
  local inactive_lines, warn_underline = {}, false
  for _, m in ipairs(marks) do
    local d = m[4]
    eq(d.hl_group == 'DiagnosticUnnecessary', false)
    if d.sign_text and vim.trim(d.sign_text) == '┊' then
      inactive_lines[#inactive_lines + 1] = m[2]
      eq(d.sign_hl_group, 'InactiveCodeSign')
    end
    if d.virt_text then
      for _, chunk in ipairs(d.virt_text) do
        eq(chunk[1]:find('inactive', 1, true), nil)
      end
    end
    if d.hl_group == 'DiagnosticUnderlineWarn' then
      warn_underline = m[2] == 4
    end
  end
  table.sort(inactive_lines)
  eq(inactive_lines, { 1, 2, 3 })
  eq(warn_underline, true)
  eq(#vim.diagnostic.get(buf, { namespace = ns }), 2)
  vim.api.nvim_buf_delete(buf, { force = true })
end

return T
