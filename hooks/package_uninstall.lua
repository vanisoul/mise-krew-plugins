local krew = require("krew")

-- mise sends only plugins it installed and no config declares; remove
-- exactly those. A plugin that now comes from another index is no longer
-- the one mise installed, so it stays. Dry runs never reach this hook.
function PLUGIN:PackageUninstall(ctx)
    local root = krew.root()

    krew.each(ctx.packages, function(_, pkg)
        local receipt = krew.receipt(root, pkg.plugin)
        if not receipt then
            print("skipping " .. pkg.spec .. ": already removed")
        elseif receipt.index ~= pkg.index then
            print("skipping " .. pkg.spec .. ": " .. pkg.plugin .. " is now installed from index '"
                .. receipt.index .. "'")
        else
            print("uninstalling " .. pkg.spec)
            krew.uninstall(root, pkg)
        end
    end, true)
end
