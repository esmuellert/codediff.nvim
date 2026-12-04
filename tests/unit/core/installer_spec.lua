local install = require("codediff.core.installer.common")

describe("shared native installer", function()
  local original_notify
  local original_download_file
  local original_command_exists
  local original_run

  before_each(function()
    original_notify = vim.notify
    original_download_file = install.download_file
    original_command_exists = install.command_exists
    original_run = install.run
  end)

  after_each(function()
    vim.notify = original_notify
    install.download_file = original_download_file
    install.command_exists = original_command_exists
    install.run = original_run
  end)

  it("uses curl with the established download arguments", function()
    local command
    install.command_exists = function(candidate)
      return candidate == "curl"
    end
    install.run = function(candidate)
      command = candidate
      return true
    end

    local ok = install.download_file("https://example.test/asset", "/tmp/asset")

    assert.is_true(ok)
    assert.same({ "curl", "-fsSL", "-o", "/tmp/asset", "https://example.test/asset" }, command)
  end)

  it("provides the same install notifications to every native asset", function()
    local messages = {}
    local downloaded
    vim.notify = function(message)
      messages[#messages + 1] = message
    end
    install.download_file = function(url, destination)
      downloaded = { url, destination }
      return true
    end

    local ok = install.download({
      name = "native-tool",
      version = "1.2.3",
      os = "macos",
      arch = "arm64",
      url = "https://example.test/native-tool",
      destination = "/tmp/native-tool",
    })
    install.notify_success("native-tool")

    assert.is_true(ok)
    assert.same({ "https://example.test/native-tool", "/tmp/native-tool" }, downloaded)
    assert.same({
      "Installing native-tool v1.2.3 for macos arm64...",
      "Downloading from: https://example.test/native-tool",
      "Successfully installed native-tool!",
    }, messages)
  end)

  it("keeps silent installs silent", function()
    local notifications = 0
    vim.notify = function()
      notifications = notifications + 1
    end
    install.download_file = function()
      return true
    end

    install.download({
      name = "native-tool",
      version = "1.2.3",
      os = "linux",
      arch = "x64",
      url = "https://example.test/native-tool",
      destination = "/tmp/native-tool",
      silent = true,
    })
    install.notify_success("native-tool", true)

    assert.equals(0, notifications)
  end)
end)

describe("watcher old binary cleanup", function()
  local original_watcher
  local original_path_mod
  local original_override
  local original_no_auto_install
  local original_notify
  local original_download
  local original_run
  local original_exepath
  local original_os_remove
  local plugin_root
  local extension

  before_each(function()
    original_watcher = package.loaded["codediff.core.installer.watcher"]
    original_path_mod = package.loaded["codediff.core.path"]
    original_override = vim.env.CODEDIFF_WATCHER_PATH
    original_no_auto_install = vim.env.CODEDIFF_WATCHER_NO_AUTO_INSTALL
    original_notify = vim.notify
    original_download = install.download
    original_run = install.run
    original_exepath = vim.fn.exepath
    original_os_remove = os.remove

    vim.env.CODEDIFF_WATCHER_PATH = nil
    vim.env.CODEDIFF_WATCHER_NO_AUTO_INSTALL = nil

    plugin_root = vim.fn.tempname()
    vim.fn.mkdir(plugin_root, "p")
    extension = require("ffi").os == "Windows" and ".exe" or ""

    package.loaded["codediff.core.path"] = {
      get_plugin_root = function()
        return plugin_root
      end,
    }
    vim.notify = function() end
    vim.fn.exepath = function()
      return ""
    end
    install.download = function()
      return true
    end
    install.run = function(cmd)
      local destination
      if cmd[1] == "tar" or cmd[1]:lower():match("tar%.exe$") then
        destination = cmd[5]
      else
        destination = cmd[4]:match("%-DestinationPath '([^']+)'")
      end
      vim.fn.writefile({ "new-watcher" }, destination .. "/codediff-watcher" .. extension)
      return true
    end

    package.loaded["codediff.core.installer.watcher"] = nil
  end)

  after_each(function()
    package.loaded["codediff.core.installer.watcher"] = original_watcher
    package.loaded["codediff.core.path"] = original_path_mod
    vim.env.CODEDIFF_WATCHER_PATH = original_override
    vim.env.CODEDIFF_WATCHER_NO_AUTO_INSTALL = original_no_auto_install
    vim.notify = original_notify
    install.download = original_download
    install.run = original_run
    vim.fn.exepath = original_exepath
    os.remove = original_os_remove
    vim.fn.delete(plugin_root, "rf")
  end)

  it("removes old codediff-watcher_* binaries while preserving current binary and unrelated files", function()
    local old_unix = plugin_root .. "/codediff-watcher_0.22.0"
    local old_win = plugin_root .. "/codediff-watcher_0.23.1.exe"
    local unrelated_lib = plugin_root .. "/libvscode_diff_0.23.2.so"
    local unrelated_doc = plugin_root .. "/README.md"
    local old_dir = plugin_root .. "/codediff-watcher_0.21.0"

    vim.fn.writefile({ "old" }, old_unix)
    vim.fn.writefile({ "old" }, old_win)
    vim.fn.writefile({ "lib" }, unrelated_lib)
    vim.fn.writefile({ "doc" }, unrelated_doc)
    vim.fn.mkdir(old_dir, "p")

    local watcher = require("codediff.core.installer.watcher")
    local resolved_path, resolved_err
    watcher.ensure(function(path, err)
      resolved_path = path
      resolved_err = err
    end)

    local expected = plugin_root .. "/codediff-watcher_" .. watcher.VERSION .. extension
    assert.is_nil(resolved_err)
    assert.equals(expected, resolved_path)
    assert.equals(1, vim.fn.filereadable(expected))
    assert.equals(0, vim.fn.filereadable(old_unix))
    assert.equals(0, vim.fn.filereadable(old_win))
    assert.equals(1, vim.fn.filereadable(unrelated_lib))
    assert.equals(1, vim.fn.filereadable(unrelated_doc))
    assert.equals(1, vim.fn.isdirectory(old_dir))
  end)

  it("does not fail installation when removing a locked old binary raises an error", function()
    local locked_old = plugin_root .. "/codediff-watcher_0.22.0"
    vim.fn.writefile({ "locked" }, locked_old)

    os.remove = function(target)
      if target == locked_old then
        error("permission denied")
      end
      return original_os_remove(target)
    end

    local watcher = require("codediff.core.installer.watcher")
    local resolved_path, resolved_err
    watcher.ensure(function(path, err)
      resolved_path = path
      resolved_err = err
    end)

    local expected = plugin_root .. "/codediff-watcher_" .. watcher.VERSION .. extension
    assert.is_nil(resolved_err)
    assert.equals(expected, resolved_path)
    assert.equals(1, vim.fn.filereadable(expected))
  end)
end)

describe("watcher Windows extraction", function()
  local original_watcher
  local original_path_mod
  local original_override
  local original_no_auto_install
  local original_system_root
  local original_notify
  local original_detect_os
  local original_detect_arch
  local original_download
  local original_run
  local original_exepath
  local original_executable
  local plugin_root
  local extension

  before_each(function()
    original_watcher = package.loaded["codediff.core.installer.watcher"]
    original_path_mod = package.loaded["codediff.core.path"]
    original_override = vim.env.CODEDIFF_WATCHER_PATH
    original_no_auto_install = vim.env.CODEDIFF_WATCHER_NO_AUTO_INSTALL
    original_system_root = vim.env.SystemRoot
    original_notify = vim.notify
    original_detect_os = install.detect_os
    original_detect_arch = install.detect_arch
    original_download = install.download
    original_run = install.run
    original_exepath = vim.fn.exepath
    original_executable = vim.fn.executable

    vim.env.CODEDIFF_WATCHER_PATH = nil
    vim.env.CODEDIFF_WATCHER_NO_AUTO_INSTALL = nil
    vim.env.SystemRoot = "C:\\Windows"

    plugin_root = vim.fn.tempname()
    vim.fn.mkdir(plugin_root, "p")
    extension = require("ffi").os == "Windows" and ".exe" or ""

    package.loaded["codediff.core.path"] = {
      get_plugin_root = function()
        return plugin_root
      end,
    }
    vim.notify = function() end
    vim.fn.exepath = function()
      return ""
    end
    install.detect_os = function()
      return "windows"
    end
    install.detect_arch = function()
      return "x64"
    end
    install.download = function()
      return true
    end

    package.loaded["codediff.core.installer.watcher"] = nil
  end)

  after_each(function()
    package.loaded["codediff.core.installer.watcher"] = original_watcher
    package.loaded["codediff.core.path"] = original_path_mod
    vim.env.CODEDIFF_WATCHER_PATH = original_override
    vim.env.CODEDIFF_WATCHER_NO_AUTO_INSTALL = original_no_auto_install
    vim.env.SystemRoot = original_system_root
    vim.notify = original_notify
    install.detect_os = original_detect_os
    install.detect_arch = original_detect_arch
    install.download = original_download
    install.run = original_run
    vim.fn.exepath = original_exepath
    vim.fn.executable = original_executable
    vim.fn.delete(plugin_root, "rf")
  end)

  it("uses System32 tar.exe when present on Windows even if tar is on PATH", function()
    local executed_cmd
    vim.fn.executable = function(candidate)
      if candidate == "C:\\Windows\\System32\\tar.exe" or candidate == "tar" then
        return 1
      end
      return 0
    end
    install.run = function(cmd)
      executed_cmd = cmd
      vim.fn.writefile({ "new-watcher" }, cmd[5] .. "/codediff-watcher" .. extension)
      return true
    end

    local watcher = require("codediff.core.installer.watcher")
    local resolved_path, resolved_err
    watcher.ensure(function(path, err)
      resolved_path = path
      resolved_err = err
    end)

    assert.is_nil(resolved_err)
    assert.is_not_nil(resolved_path)
    assert.equals("C:\\Windows\\System32\\tar.exe", executed_cmd[1])
    assert.equals("-xf", executed_cmd[2])
    assert.equals("-C", executed_cmd[4])
  end)

  it("falls back to powershell with ErrorActionPreference Stop when System32 tar.exe is absent", function()
    local executed_cmd
    vim.fn.executable = function(candidate)
      if candidate == "tar" then
        return 1
      end
      return 0
    end
    install.run = function(cmd)
      executed_cmd = cmd
      local destination = cmd[4]:match("%-DestinationPath '([^']+)'")
      vim.fn.writefile({ "new-watcher" }, destination .. "/codediff-watcher" .. extension)
      return true
    end

    local watcher = require("codediff.core.installer.watcher")
    local resolved_path, resolved_err
    watcher.ensure(function(path, err)
      resolved_path = path
      resolved_err = err
    end)

    assert.is_nil(resolved_err)
    assert.is_not_nil(resolved_path)
    assert.equals("powershell", executed_cmd[1])
    assert.equals("-NoProfile", executed_cmd[2])
    assert.equals("-Command", executed_cmd[3])
    assert.is_truthy(executed_cmd[4]:match("^%$ErrorActionPreference = 'Stop'; Expand%-Archive"))
  end)
end)

describe("common.run PowerShell environment isolation", function()
  local original_system
  local original_environ

  before_each(function()
    original_system = vim.system
    original_environ = vim.fn.environ
  end)

  after_each(function()
    vim.system = original_system
    vim.fn.environ = original_environ
  end)

  it("unsets PSModulePath via clear_env when invoking powershell", function()
    local captured_opts
    vim.fn.environ = function()
      return {
        PATH = "/usr/bin",
        PSModulePath = "C:\\Program Files\\PowerShell\\7\\Modules",
        psmodulepath = "duplicate",
        SystemRoot = "C:\\Windows",
      }
    end
    vim.system = function(_, opts)
      captured_opts = opts
      return {
        wait = function()
          return { code = 0, stdout = "ok", stderr = "" }
        end,
      }
    end

    local ok, out = install.run({ "powershell", "-NoProfile", "-Command", "Write-Host ok" })

    assert.is_true(ok)
    assert.equals("ok", out)
    assert.is_true(captured_opts.clear_env)
    assert.is_nil(captured_opts.env.PSModulePath)
    assert.is_nil(captured_opts.env.psmodulepath)
    assert.equals("C:\\Windows", captured_opts.env.SystemRoot)
    assert.equals("/usr/bin", captured_opts.env.PATH)
  end)

  it("does not set clear_env for non-powershell commands", function()
    local captured_opts
    vim.system = function(_, opts)
      captured_opts = opts
      return {
        wait = function()
          return { code = 0, stdout = "", stderr = "" }
        end,
      }
    end

    local ok = install.run({ "tar", "-xf", "archive.zip", "-C", "dest" })

    assert.is_true(ok)
    assert.is_nil(captured_opts.clear_env)
    assert.is_nil(captured_opts.env)
  end)
end)
