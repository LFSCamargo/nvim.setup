-- Shared workspace and child-Neovim helpers for mini.test suites.
local MiniTest = require('mini.test')

local M = {}

function M.root()
  return vim.fn.getcwd()
end

local function write_executable(path, lines)
  vim.fn.writefile(lines, path)
  vim.uv.fs_chmod(path, tonumber('755', 8))
end

local function git(repo, args)
  local cmd = { 'git', '-C', repo }
  vim.list_extend(cmd, args)
  local res = vim.system(cmd, { text = true }):wait()
  if res.code ~= 0 then
    error('git failed: ' .. table.concat(cmd, ' ') .. '\n' .. (res.stderr or ''))
  end
  return res.stdout or ''
end

-- Create an isolated temp repo, mock agent CLIs, and XDG directories.
function M.make_workspace()
  local dir = vim.fn.tempname()
  local repo = dir .. '/repo'
  local bin = dir .. '/bin'
  vim.fn.mkdir(repo, 'p')
  vim.fn.mkdir(bin, 'p')
  vim.fn.mkdir(dir .. '/state', 'p')
  vim.fn.mkdir(dir .. '/cache', 'p')
  vim.fn.mkdir(dir .. '/runtime', 'p')

  git(repo, { 'init', '-q' })
  git(repo, { 'config', 'user.name', 'Test' })
  git(repo, { 'config', 'user.email', 'test@example.invalid' })
  git(repo, { 'config', 'commit.gpgsign', 'false' })
  vim.fn.writefile({ 'before' }, repo .. '/changed file.txt')
  vim.fn.writefile({ 'before' }, repo .. '/deleted.txt')
  vim.fn.writefile({ 'export const ok = true' }, repo .. '/app.ts')
  git(repo, { 'add', '--', 'changed file.txt', 'deleted.txt', 'app.ts' })
  git(repo, { 'commit', '-qm', 'initial' })

  vim.fn.writefile({ 'after' }, repo .. '/changed file.txt')
  vim.uv.fs_unlink(repo .. '/deleted.txt')
  vim.fn.writefile({ 'new' }, repo .. '/new.txt')
  vim.fn.writefile({ 'fn main() {}' }, repo .. '/lib.rs')

  local opener = {
    '#!/bin/sh',
    'printf "%s\\n" "$@" > "$E2E_DIR/open-args"',
  }
  write_executable(bin .. '/open', opener)
  write_executable(bin .. '/xdg-open', opener)

  local mock_cli = {
    '#!/bin/sh',
    'if [ "$1" = "create-chat" ]; then',
    '  echo "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"',
    '  exit 0',
    'fi',
    'printf "%s\\n" "$*" > "$E2E_DIR/$(basename "$0")-args"',
    'stty raw -echo 2>/dev/null || true',
    'cat > "$E2E_DIR/$(basename "$0")-input"',
  }
  for _, name in ipairs({ 'codex', 'agent', 'claude', 'opencode', 'agy' }) do
    write_executable(bin .. '/' .. name, mock_cli)
  end

  return {
    dir = dir,
    repo = repo,
    bin = bin,
    cleanup = function()
      pcall(vim.fn.delete, dir, 'rf')
    end,
  }
end

function M.with_env(ws, fn)
  local prev = {
    E2E_DIR = vim.env.E2E_DIR,
    XDG_STATE_HOME = vim.env.XDG_STATE_HOME,
    XDG_CACHE_HOME = vim.env.XDG_CACHE_HOME,
    XDG_RUNTIME_DIR = vim.env.XDG_RUNTIME_DIR,
    PATH = vim.env.PATH,
    NVIM_WRAPPER = vim.env.NVIM_WRAPPER,
  }
  vim.env.E2E_DIR = ws.dir
  vim.env.XDG_STATE_HOME = ws.dir .. '/state'
  vim.env.XDG_CACHE_HOME = ws.dir .. '/cache'
  vim.env.XDG_RUNTIME_DIR = ws.dir .. '/runtime'
  vim.env.PATH = ws.bin .. ':' .. (prev.PATH or '')
  vim.env.NVIM_WRAPPER = '0'
  local ok, res = pcall(fn)
  for k, v in pairs(prev) do
    vim.env[k] = v
  end
  if not ok then
    error(res, 0)
  end
  return res
end

function M.start_child(child, ws, opts)
  opts = opts or {}
  local cols = opts.columns or 120
  local rows = opts.lines or 36
  local root = M.root()
  M.with_env(ws, function()
    child.restart({
      '--cmd',
      ('set lines=%d columns=%d'):format(rows, cols),
      '--cmd',
      'set runtimepath^=' .. vim.fn.fnameescape(root .. '/nvim'),
      '-u',
      'NONE',
      '-c',
      'luafile ' .. vim.fn.fnameescape(root .. '/tests/child_init.lua'),
    })
  end)
  if opts.ui ~= false then
    child.api.nvim_ui_attach(cols, rows, { rgb = true })
  end
  if opts.cd ~= false then
    child.lua('vim.cmd.cd(vim.fn.fnameescape(...))', { ws.repo })
  end
  if opts.home ~= false then
    child.lua([[
      local win = vim.api.nvim_get_current_win()
      local blank = vim.api.nvim_win_get_buf(win)
      require('modules.home').show(win)
      if vim.api.nvim_buf_is_valid(blank) then
        pcall(vim.api.nvim_buf_delete, blank, { force = true })
      end
    ]])
  end
end

function M.wait_for(predicate, msg, timeout_ms)
  local ok = vim.wait(timeout_ms or 3000, function()
    local success, val = pcall(predicate)
    return success and val == true
  end, 15)
  if not ok then
    error('Timed out waiting for: ' .. (msg or 'condition'), 2)
  end
end

M.eq = MiniTest.expect.equality
M.neq = MiniTest.expect.no_equality

return M
