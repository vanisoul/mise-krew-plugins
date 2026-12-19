local krew = require("krew")

-- Installs missing plugins. Krew refreshes its indexes before every
-- install anyway, so ctx.update needs no extra work: the indexes are
-- updated once per batch, then each plugin installs on its own so one
-- failure does not stop the rest.
function PLUGIN:PackageInstall(ctx)
    krew.check_conflicts(ctx.packages)
    local root = krew.root()
    local update_indexes = krew.index_updater(root)

    krew.each(ctx.packages, function(_, pkg)
        if krew.matching_receipt(root, pkg) then
            print("skipping " .. pkg.spec .. ": already installed")
            return
        end
        if ctx.dry_run then
            print("would install " .. pkg.spec)
            return
        end
        update_indexes()
        krew.index_version(root, pkg)
        print("installing " .. pkg.spec)
        krew.install(root, pkg)
        if not krew.installed_from(krew.receipt(root, pkg.plugin), pkg) then
            error("kubectl krew install exited 0 but wrote no receipt for index '" .. pkg.index .. "'", 0)
        end
    end)
end
