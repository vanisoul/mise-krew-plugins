-- Shared helpers for the Krew package manager hooks.
--
-- A package name is a plugin in the form `kubectl krew install` accepts:
--   NAME          -> a plugin from Krew's default index
--   INDEX/NAME    -> a plugin from an index added with `kubectl krew index add`
-- Each plugin has exactly one spelling: the default index is written
-- without a prefix, so `default/NAME` is rejected.
--
-- Krew keeps one receipt per plugin name, $KREW_ROOT/receipts/NAME.yaml,
-- that records the index the plugin came from (status.source.name; empty
-- means the default index). A request is installed when that receipt
-- exists and names the requested index. PackageInstalled reads receipts
-- directly, because every `kubectl krew` command creates directories and
-- may migrate the index layout before it runs.
--
-- Krew installs the version the index lists and nothing else, so there
-- are no version pins.

local cmd = require("cmd")
local file = require("file")

local M = {}

M.DEFAULT_INDEX = "default"

-- Receipts of plugins installed with --manifest carry this index name.
local DETACHED_INDEX = "detached"

-- Names Krew's IsSafePluginName rejects.
local WINDOWS_FORBIDDEN = {
    CON = true, PRN = true, AUX = true, NUL = true,
    COM1 = true, COM2 = true, COM3 = true, COM4 = true, COM5 = true,
    COM6 = true, COM7 = true, COM8 = true, COM9 = true,
    LPT1 = true, LPT2 = true, LPT3 = true, LPT4 = true, LPT5 = true,
    LPT6 = true, LPT7 = true, LPT8 = true, LPT9 = true,
}

-- Krew: ^[\w-]+$ (ASCII), minus the reserved Windows device names.
local function safe_plugin_name(name)
    return name:match("^[%w_%-]+$") ~= nil and not WINDOWS_FORBIDDEN[name:upper()]
end

-- Krew: ^[A-Za-z0-9_-]+$
local function valid_index_name(name)
    return name:match("^[%w_%-]+$") ~= nil
end

local USAGE = "expected NAME (default index) or INDEX/NAME (custom index)"

-- Parse "NAME" or "INDEX/NAME". Returns the parts, or nil and a message.
function M.parse(name)
    if type(name) ~= "string" or name == "" then
        return nil, "invalid krew package '" .. tostring(name) .. "': " .. USAGE
    end
    local index, plugin = name:match("^([^/]*)/([^/]*)$")
    local explicit = index ~= nil
    if not explicit then
        if name:find("/", 1, true) then
            return nil, "invalid krew package '" .. name .. "': " .. USAGE
        end
        index, plugin = M.DEFAULT_INDEX, name
    elseif index == M.DEFAULT_INDEX then
        return nil, "invalid krew package '" .. name .. "': write default-index plugins without a prefix, as '"
            .. plugin .. "'"
    elseif index == DETACHED_INDEX then
        return nil, "invalid krew package '" .. name .. "': '" .. DETACHED_INDEX
            .. "' is how Krew marks plugins installed from a manifest file, not an index"
    elseif not valid_index_name(index) then
        return nil, "invalid krew package '" .. name .. "': index name '" .. index
            .. "' must match [A-Za-z0-9_-]+"
    end
    if not safe_plugin_name(plugin) then
        return nil, "invalid krew package '" .. name .. "': plugin name '" .. plugin
            .. "' must match [A-Za-z0-9_-]+"
    end
    return {
        index = index,
        plugin = plugin,
        -- The argument `kubectl krew install` takes.
        spec = explicit and (index .. "/" .. plugin) or plugin,
    }
end

-- Krew's root, as Krew itself resolves it: $KREW_ROOT, else $HOME/.krew.
-- Hook commands run in the home directory while the file module resolves
-- relative paths against mise's working directory, so a relative
-- KREW_ROOT would point the two at different places.
function M.root()
    local root = os.getenv("KREW_ROOT")
    if root == nil or root == "" then
        local home = os.getenv("HOME")
        if home == nil or home == "" then
            error("cannot locate the Krew root: neither KREW_ROOT nor HOME is set", 0)
        end
        root = file.join_path(home, ".krew")
    end
    if root:sub(1, 1) ~= "/" then
        error("KREW_ROOT must be an absolute path, got '" .. root .. "'", 0)
    end
    return root
end

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function scalar(raw)
    local v = trim((raw:gsub("%s+#.*$", "")))
    return v:match('^"(.*)"$') or v:match("^'(.*)'$") or v
end

-- Read the plain scalars at the given dotted key paths from a YAML
-- document such as a Krew receipt or plugin manifest. It follows block
-- mappings and skips block scalars and sequence items, which is all the
-- structure on the way to the keys used here (metadata.name,
-- spec.version, status.source.name).
function M.yaml_values(text, wanted)
    local found = {}
    local stack = {}
    local block_indent = nil

    local function handle(indent, body)
        while #stack > 0 and stack[#stack].indent >= indent do
            table.remove(stack)
        end
        if body == "-" or body:sub(1, 2) == "- " then
            table.insert(stack, { indent = indent, key = "[]" })
            local rest = body:sub(2):match("^ *(.*)$")
            if rest ~= "" then
                handle(indent + 1 + #body:sub(2):match("^ *"), rest)
            end
            return
        end
        local key, rest = body:match("^([%w_%-%.]+):%s*(.-)%s*$")
        if not key then
            return
        end
        if rest == "" or rest:sub(1, 1) == "#" then
            table.insert(stack, { indent = indent, key = key })
        elseif rest:match("^[|>]") then
            block_indent = indent
        else
            local parts = {}
            for _, entry in ipairs(stack) do
                table.insert(parts, entry.key)
            end
            table.insert(parts, key)
            local path = table.concat(parts, ".")
            if wanted[path] and found[path] == nil then
                found[path] = scalar(rest)
            end
        end
    end

    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        line = line:gsub("\r$", "")
        local indent = #line:match("^ *")
        local body = line:sub(indent + 1)
        local blank = body == "" or body:match("^%s*$") ~= nil
        if block_indent and (blank or indent > block_indent) then
            -- inside a block scalar
        else
            block_indent = nil
            if not blank and body:sub(1, 1) ~= "#" and body ~= "---" then
                handle(indent, body)
            end
        end
    end
    return found
end

-- The receipt of an installed plugin, or nil. Read-only.
function M.receipt(root, plugin)
    local path = file.join_path(root, "receipts", plugin .. ".yaml")
    local stat = file.stat(path)
    if stat == nil then
        return nil
    end
    if stat.is_dir then
        error("unexpected directory at Krew receipt path " .. path, 0)
    end
    local ok, text = pcall(file.read, path)
    if not ok then
        error("cannot read Krew receipt " .. path .. ": " .. tostring(text), 0)
    end
    local values = M.yaml_values(text, {
        ["metadata.name"] = true,
        ["spec.version"] = true,
        ["status.source.name"] = true,
    })
    local index = values["status.source.name"]
    if index == nil or index == "" then
        index = M.DEFAULT_INDEX
    end
    return {
        index = index,
        name = values["metadata.name"],
        version = values["spec.version"],
        path = path,
    }
end

-- The receipt when the plugin is installed from the requested index; nil
-- when it is missing. A receipt from another index is an error, because
-- Krew would skip the install and keep the plugin from that index.
function M.matching_receipt(root, pkg)
    local receipt = M.receipt(root, pkg.plugin)
    if receipt and receipt.index ~= pkg.index then
        local from = receipt.index == DETACHED_INDEX and "a local manifest (--manifest)"
            or ("index '" .. receipt.index .. "'")
        error(pkg.plugin .. " is already installed from " .. from .. ", not index '" .. pkg.index
            .. "'; run `kubectl krew uninstall " .. pkg.plugin .. "` to switch, or change the declaration", 0)
    end
    return receipt
end

function M.installed_from(receipt, pkg)
    return receipt ~= nil and receipt.index == pkg.index
end

local function index_dir(root, index)
    return file.join_path(root, "index", index)
end

-- The version the local copy of the index lists. Fails with a diagnostic
-- when the index has not been added or no longer has the plugin.
function M.index_version(root, pkg)
    local dir = index_dir(root, pkg.index)
    local stat = file.stat(dir)
    if stat == nil or not stat.is_dir then
        if pkg.index == M.DEFAULT_INDEX then
            error("Krew's default index is not added in " .. root .. "; run `kubectl krew index add default "
                .. "https://github.com/kubernetes-sigs/krew-index.git`", 0)
        end
        error("Krew index '" .. pkg.index .. "' is not added in " .. root .. "; run `kubectl krew index add "
            .. pkg.index .. " <git-url>` first", 0)
    end
    local manifest = file.join_path(dir, "plugins", pkg.plugin .. ".yaml")
    if file.stat(manifest) == nil then
        error("plugin '" .. pkg.plugin .. "' does not exist in Krew index '" .. pkg.index .. "'", 0)
    end
    local values = M.yaml_values(file.read(manifest), { ["spec.version"] = true })
    return values["spec.version"]
end

-- Keep Krew's stderr from a failed command, without the Lua traceback the
-- cmd module appends, so the batch summary stays readable.
local function command_error(err)
    local message = tostring(err)
    message = message:gsub("\n?stack traceback:.*$", "")
    message = message:gsub("^runtime error: ", "")
    return trim(message)
end

local function exec(root, command, plugin, label)
    local ok, result = pcall(cmd.exec, command, { env = { KREW_ROOT = root, KREW_PLUGIN = plugin } })
    if not ok then
        error("`" .. label .. "` failed: " .. command_error(result), 0)
    end
    return result
end

-- Returns a function that refreshes every local index once per hook call,
-- as `kubectl krew install` and `upgrade` do on their own, so the
-- per-plugin commands can skip it with --no-update-index. A failure is
-- remembered so the remaining plugins report it without retrying.
function M.index_updater(root)
    local done, failure = false, nil
    return function()
        if failure then
            error("Krew index update failed earlier in this batch: " .. failure, 0)
        end
        if done then
            return
        end
        print("updating Krew plugin indexes")
        local ok, err = pcall(exec, root, "kubectl-krew update", nil, "kubectl krew update")
        if not ok then
            failure = tostring(err)
            error(failure, 0)
        end
        done = true
    end
end

function M.install(root, pkg)
    exec(root, 'kubectl-krew install --no-update-index -- "$KREW_PLUGIN"', pkg.spec,
        "kubectl krew install " .. pkg.spec)
end

-- Krew upgrades a plugin from the index in its receipt and does not
-- accept INDEX/NAME here.
function M.upgrade(root, pkg)
    exec(root, 'kubectl-krew upgrade --no-update-index -- "$KREW_PLUGIN"', pkg.plugin,
        "kubectl krew upgrade " .. pkg.plugin)
end

function M.uninstall(root, pkg)
    exec(root, 'kubectl-krew uninstall -- "$KREW_PLUGIN"', pkg.plugin, "kubectl krew uninstall " .. pkg.plugin)
end

-- Krew can hold one copy of a plugin name. Reject a batch that asks for
-- the same plugin from two indexes, so the result does not depend on
-- declaration order.
function M.check_conflicts(packages)
    local seen, conflicts = {}, {}
    for _, request in ipairs(packages) do
        local pkg = M.parse(request.name)
        if pkg then
            local first = seen[pkg.plugin]
            if not first then
                seen[pkg.plugin] = request.name
            elseif first ~= request.name then
                table.insert(conflicts, first .. " vs " .. request.name)
            end
        end
    end
    if #conflicts > 0 then
        error("conflicting krew declarations for the same plugin name; Krew installs one copy of each name:\n  "
            .. table.concat(conflicts, "\n  "), 0)
    end
end

-- Run fn for each request, keep going after a failure, and fail the batch
-- at the end so mise still re-reads the packages that did change.
-- Install and upgrade requests carry a version only when pinned, which
-- mise filters out for this manager; PackageUninstall passes
-- with_versions, because there the version is the installed one.
function M.each(packages, fn, with_versions)
    local failures = {}
    for _, request in ipairs(packages) do
        local pkg, err = M.parse(request.name)
        local ok = pkg ~= nil
        if ok and request.version ~= nil and not with_versions then
            ok, err = false, "Krew installs the version its index lists; version pins are not supported"
        elseif ok then
            ok, err = pcall(fn, request, pkg)
        end
        if not ok then
            table.insert(failures, request.name .. ": " .. tostring(err))
        end
    end
    if #failures > 0 then
        error(#failures .. " krew plugin(s) failed:\n  " .. table.concat(failures, "\n  "), 0)
    end
end

return M
