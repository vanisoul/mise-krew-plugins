local krew = require("krew")

-- Read-only: reads Krew receipts, never runs kubectl-krew or prompts.
function PLUGIN:PackageInstalled(ctx)
    krew.check_conflicts(ctx.packages)
    local root = krew.root()

    local results = {}
    for _, request in ipairs(ctx.packages) do
        -- An invalid name, or a plugin installed from another index, is
        -- reported missing so the other packages keep their status;
        -- PackageInstall then fails it with the reason.
        local pkg = krew.parse(request.name)
        local receipt = pkg and krew.receipt(root, pkg.plugin)
        local installed = pkg ~= nil and krew.installed_from(receipt, pkg)
        table.insert(results, {
            name = request.name,
            state = installed and "installed" or "missing",
            version = installed and receipt.version or nil,
        })
    end
    return { packages = results }
end
