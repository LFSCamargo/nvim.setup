-- Inactive code (rust-analyzer `inactive-code`, e.g. code behind a disabled #[cfg]):
-- no gray "unnecessary" fill, underline, or virtual text; mark each line in the
-- sign column instead. The diagnostic itself stays, so hover/float still explain why.

local api = vim.api
local M = { sign = '┊', hl = 'InactiveCodeSign', priority = 5 }

function M.is_inactive(d)
  local code = d.code or vim.tbl_get(d, 'user_data', 'lsp', 'code')
  -- rust-analyzer reports `inactive_code`; its settings call it `inactive-code`.
  return code == 'inactive_code' or code == 'inactive-code'
end

local function active_only(diagnostics)
  return vim.tbl_filter(function(d)
    return not M.is_inactive(d)
  end, diagnostics)
end

-- Built-in handlers draw everything except inactive code.
for _, name in ipairs({ 'underline', 'virtual_text', 'virtual_lines', 'signs' }) do
  local orig = vim.diagnostic.handlers[name]
  if orig and not orig._skips_inactive then
    vim.diagnostic.handlers[name] = setmetatable({
      _skips_inactive = true,
      show = function(namespace, bufnr, diagnostics, opts)
        return orig.show(namespace, bufnr, active_only(diagnostics), opts)
      end,
    }, { __index = orig })
  end
end

local namespaces = {}
local function mark_ns(namespace)
  namespaces[namespace] = namespaces[namespace] or api.nvim_create_namespace('nvim_setup.inactive_code.' .. namespace)
  return namespaces[namespace]
end

vim.diagnostic.handlers.inactive_code = {
  show = function(namespace, bufnr, diagnostics)
    local ns = mark_ns(namespace)
    if not api.nvim_buf_is_valid(bufnr) then
      return
    end
    api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    local count = api.nvim_buf_line_count(bufnr)
    for _, d in ipairs(diagnostics) do
      if M.is_inactive(d) then
        local last = d.end_lnum or d.lnum
        -- A range ending at column 0 does not include that line.
        if last > d.lnum and (d.end_col or 0) == 0 then
          last = last - 1
        end
        for lnum = d.lnum, math.min(last, count - 1) do
          api.nvim_buf_set_extmark(bufnr, ns, lnum, 0, {
            sign_text = M.sign,
            sign_hl_group = M.hl,
            priority = M.priority,
          })
        end
      end
    end
  end,
  hide = function(namespace, bufnr)
    if namespaces[namespace] and api.nvim_buf_is_valid(bufnr) then
      api.nvim_buf_clear_namespace(bufnr, namespaces[namespace], 0, -1)
    end
  end,
}

local function highlights()
  api.nvim_set_hl(0, M.hl, { link = 'Comment', default = true })
end
highlights()
api.nvim_create_autocmd('ColorScheme', { callback = highlights })

return M
