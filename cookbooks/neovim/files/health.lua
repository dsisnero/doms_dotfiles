-- Smoke test for the AstroNvim config, run by cookbooks/neovim/default.rb:
--
--   nvim --headless "+luafile <this file>" +qa!
--
-- It checks the failure modes that are silent until something else breaks:
--
--  1. `ensure_installed` names. The two Mason plugins take *different* name
--     spaces -- mason-lspconfig wants lspconfig server names ("ruby_lsp") and
--     maps them to packages itself, mason-tool-installer wants Mason package
--     names ("ruby-lsp"). A server name in the package list made
--     `:MasonToolsUpdate` abort with `Cannot find package "ruby_lsp"`, i.e. the
--     <leader>up key. Names are read from lazy's resolved plugin options, so the
--     check follows whatever the config computes (AstroNvim defaults included).
--  2. The ruby-lsp command for a project. `{ "bundle", "exec", "ruby-lsp" }`
--     starts nothing in projects whose Gemfile lacks the gem, and the buffer
--     just has no server. The command is resolved through lua/user/ruby_lsp.lua
--     and executed with `--version` in a throwaway project, and the two
--     bundle-aware branches are checked for shape.
--
-- FAIL lines make the script exit non-zero so the cookbook can warn. It never
-- installs anything and needs no network.

local failures = {}
local function ok(fmt, ...)
  print(("[neovim-check] ok    " .. fmt):format(...))
end
local function fail(fmt, ...)
  local message = ("[neovim-check] FAIL  " .. fmt):format(...)
  failures[#failures + 1] = message
  print(message)
end

-- Mason package names configured for mason-tool-installer.
local function configured_packages()
  local ok_lazy, Plugin = pcall(require, "lazy.core.plugin")
  if not ok_lazy then
    fail("lazy.core.plugin is unavailable; cannot read plugin options")
    return {}
  end
  local plugin = require("lazy.core.config").plugins["mason-tool-installer.nvim"]
  if not plugin then
    fail("mason-tool-installer.nvim is not in the lazy plugin table")
    return {}
  end
  local opts = Plugin.values(plugin, "opts", true) or {}
  local names = {}
  for _, entry in ipairs(opts.ensure_installed or {}) do
    if type(entry) == "table" then entry = entry.name or entry[1] end
    if type(entry) == "string" then
      -- "ruby-lsp@0.24.0" -> "ruby-lsp"
      names[#names + 1] = entry:match("^([^@]+)") or entry
    end
  end
  return names
end

-- lspconfig server names configured for mason-lspconfig.
local function configured_servers()
  local ok_lazy, Plugin = pcall(require, "lazy.core.plugin")
  if not ok_lazy then return {} end
  local plugin = require("lazy.core.config").plugins["mason-lspconfig.nvim"]
  if not plugin then return {} end
  local opts = Plugin.values(plugin, "opts", true) or {}
  local names = {}
  for _, entry in ipairs(opts.ensure_installed or {}) do
    if type(entry) == "string" then
      names[#names + 1] = entry:match("^([^@]+)") or entry
    end
  end
  return names
end

local function main()
  local ok_registry, registry = pcall(require, "mason-registry")
  if not ok_registry then
    fail("mason-registry is not loadable: %s", tostring(registry))
  else
    local packages = configured_packages()
    local missing = {}
    for _, name in ipairs(packages) do
      if pcall(registry.get_package, name) then
        ok("mason package %q", name)
      else
        missing[#missing + 1] = name
        fail("mason package %q does not exist in the registry", name)
      end
    end
    if #packages == 0 then
      fail("no mason-tool-installer packages configured")
    elseif #missing == 0 then
      ok("all %d mason-tool-installer packages resolve", #packages)
    end

    local ok_map, mappings = pcall(require, "mason-lspconfig.mappings")
    if not ok_map then
      fail("mason-lspconfig.mappings is not loadable: %s", tostring(mappings))
    else
      local map = mappings.get_mason_map().lspconfig_to_package or {}
      for _, server in ipairs(configured_servers()) do
        local package = map[server]
        if package == nil then
          fail("lspconfig server %q has no mason package mapping", server)
        elseif pcall(registry.get_package, package) then
          ok("lspconfig server %q -> package %q", server, package)
        else
          fail("lspconfig server %q maps to missing package %q", server, package)
        end
      end
    end
  end

  -- Throwaway project helper: writes a Gemfile (with or without ruby-lsp) and
  -- returns its directory.
  local function scratch_project(gemfile_lines)
    local dir = vim.fn.resolve(vim.fn.tempname())
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile(gemfile_lines, dir .. "/Gemfile")
    return dir
  end

  local ok_ruby, ruby = pcall(require, "user.ruby_lsp")
  if not ok_ruby then
    fail("user.ruby_lsp is not loadable: %s", tostring(ruby))
  else
    -- 1. Plain project: the command must exist and answer --version. This is the
    --    case that used to be `bundle exec ruby-lsp` and did nothing at all.
    local plain = scratch_project { 'source "https://rubygems.org"' }
    local cmd = ruby.command(plain)
    if type(cmd) ~= "table" or type(cmd[1]) ~= "string" then
      fail("ruby_lsp.command() returned %s, expected a command list", vim.inspect(cmd))
    else
      local version_cmd = vim.list_extend(vim.deepcopy(cmd), { "--version" })
      local output = vim.fn.system(version_cmd)
      if vim.v.shell_error == 0 then
        ok("ruby_lsp in a plain project: %s -> %s", table.concat(cmd, " "), vim.trim(vim.split(output, "\n")[1] or ""))
      else
        fail("ruby_lsp in a plain project: `%s` exited %d: %s",
          table.concat(version_cmd, " "), vim.v.shell_error, vim.trim(output):gsub("\n.*", ""))
      end
    end

    -- 2. Project that pins ruby-lsp: the bundle must be honoured.
    local pinned = scratch_project { 'source "https://rubygems.org"', 'gem "ruby-lsp"' }
    local pinned_cmd = ruby.command(pinned)
    if pinned_cmd[1] == "bundle" and pinned_cmd[2] == "exec" then
      ok("ruby_lsp in a bundler project: %s", table.concat(pinned_cmd, " "))
    else
      fail("ruby_lsp in a bundler project resolved to `%s`, expected `bundle exec ruby-lsp`",
        table.concat(pinned_cmd, " "))
    end

    -- 3. ... unless the project ships a binstub, which then wins.
    vim.fn.mkdir(pinned .. "/bin", "p")
    vim.fn.writefile({ "#!/bin/sh", "exit 0" }, pinned .. "/bin/ruby-lsp")
    vim.fn.setfperm(pinned .. "/bin/ruby-lsp", "rwxr-xr-x")
    local binstub_cmd = ruby.command(pinned)
    if binstub_cmd[1] == pinned .. "/bin/ruby-lsp" then
      ok("ruby_lsp prefers the project binstub")
    else
      fail("ruby_lsp ignored the project binstub (resolved to %s)", table.concat(binstub_cmd, " "))
    end

    vim.fn.delete(plain, "rf")
    vim.fn.delete(pinned, "rf")
  end

  -- Crystal: lattice is the language server (Mason's crystalline binary is
  -- linked against llvm@22, which is not installed) and the crystal debugging
  -- configurations ride on the codelldb adapter. All of it is registered at
  -- startup, so this needs no buffer to be opened.
  local lattice = vim.fn.exepath "lattice"
  if lattice == "" then
    fail "lattice is not on PATH; the Crystal language server cannot start"
  else
    ok("crystal LSP: lattice at %s", lattice)
  end
  local lattice_config = vim.lsp.config.lattice
  if not lattice_config then
    fail "vim.lsp.config.lattice is not registered (lua/plugins/crystal.lua)"
  elseif not vim.tbl_contains(lattice_config.filetypes or {}, "crystal") then
    fail("lattice is registered without the crystal filetype: %s", vim.inspect(lattice_config.filetypes))
  else
    ok "crystal LSP config: filetypes include crystal"
  end

  local ok_dap, dap = pcall(require, "dap")
  if not ok_dap then
    fail("nvim-dap is not loadable: %s", tostring(dap))
  else
    local crystal_configs = dap.configurations.crystal or {}
    if #crystal_configs == 0 then
      fail "no nvim-dap configuration for crystal (lua/user/crystal_dap.lua)"
    else
      local names = {}
      for _, config in ipairs(crystal_configs) do names[#names + 1] = config.name end
      ok("%d crystal debug configuration(s): %s", #crystal_configs, table.concat(names, ", "))
    end
    if not dap.adapters.codelldb then
      fail "the codelldb adapter is missing, crystal debugging cannot start"
    else
      ok "crystal debugger: codelldb adapter present"
    end
  end

  return true
end

-- A crash must not look like a pass: `+qa!` would exit 0 after an error.
local ran, error_message = pcall(main)
if not ran then
  fail("health check crashed: %s", tostring(error_message))
end

if #failures > 0 then
  print(("[neovim-check] %d check(s) failed"):format(#failures))
  vim.cmd("cquit 1")
else
  print("[neovim-check] all checks passed")
end
