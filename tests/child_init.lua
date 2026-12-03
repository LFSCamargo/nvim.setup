-- Fast isolated Neovim startup for mini.test child processes.
vim.g.mapleader = ' '
vim.g.maplocalleader = ' '

local o = vim.opt
o.mouse = 'a'
o.more = false
o.swapfile = false
o.scrolloff = 5
o.termguicolors = true
o.splitright = true
o.splitbelow = true
o.ignorecase = true
o.smartcase = true
o.expandtab = true
o.shiftwidth = 2
o.tabstop = 2
o.number = true
o.relativenumber = true
o.signcolumn = 'yes'

package.loaded['nvim-web-devicons'] = {
  setup = function() end,
  get_icon = function(_, ext)
    local icons = { txt = 'T', ts = 'S', rs = 'R', lua = 'L', md = 'D' }
    return icons[ext or ''] or 'F', 'DevIconTest'
  end,
}
vim.api.nvim_set_hl(0, 'DevIconTest', { fg = 0x83a598 })

package.loaded['nvim-tree.config'] = {
  g = {
    renderer = {
      icons = {
        show = { file = true, folder = true, folder_arrow = true, git = false },
        padding = { icon = ' ', folder_arrow = ' ' },
        web_devicons = {
          file = { enable = true, color = true },
          folder = { enable = false, color = false },
        },
        glyphs = {
          default = 'F',
          symlink = 'L',
          folder = {
            default = 'D',
            open = 'O',
            empty = 'E',
            empty_open = 'Q',
            symlink = 'S',
            symlink_open = 'P',
            arrow_closed = '>',
            arrow_open = 'v',
          },
        },
      },
    },
  },
}

package.loaded['nvim-tree.api'] = {
  config = { mappings = { default_on_attach = function() end } },
  fs = {
    create = function()
      vim.g.context_tree_action = 'create'
    end,
    remove = function()
      vim.g.context_tree_action = 'remove'
    end,
    rename = function()
      vim.g.context_tree_action = 'rename'
    end,
  },
  node = {
    open = {
      edit = function()
        vim.g.context_tree_action = 'toggle'
      end,
    },
  },
  tree = {
    open = function() end,
    close = function() end,
    toggle = function() end,
    reload = function() end,
    resize = function() end,
    get_node_under_cursor = function()
      local dir = vim.env.E2E_DIR or vim.fn.getcwd()
      return { type = 'file', absolute_path = dir .. '/repo/app.ts' }
    end,
  },
}

require('modules.settings').boot()
require('modules.appearance')
require('modules.statusline')
require('modules.session')
require('modules.keys')
require('modules.images')
require('modules.agents')
require('modules.tabs')
require('modules.sidebar')
require('modules.startup')
