local krew = require("krew")

-- ctx.packages holds installed requests only, current ones included.
-- Indexes are updated once, then each plugin whose index lists another
-- version than its receipt is upgraded by name. Krew treats a named
-- upgrade of a current plugin as an error, so current ones are skipped.
function PLUGIN:PackageUpgrade(ctx)
    krew.check_conflicts(ctx.packages)
    local root = krew.root()
    local update_indexes = krew.index_updater(root)

    krew.each(ctx.packages, function(_, pkg)
        local receipt = krew.matching_receipt(root, pkg)
        if not receipt then
            error("not installed; run `mise bootstrap packages apply`", 0)
        end
        local installed = receipt.version or "unknown version"
        if ctx.dry_run then
            print("would update the indexes and upgrade " .. pkg.spec .. " if a newer version than "
                .. installed .. " is listed")
            return
        end
        update_indexes()
        local listed = krew.index_version(root, pkg)
        if listed == receipt.version then
            print("skipping " .. pkg.spec .. ": " .. installed .. " is current")
            return
        end
        print("upgrading " .. pkg.spec .. " (" .. installed .. " -> " .. tostring(listed) .. ")")
        local ok, err = pcall(krew.upgrade, root, pkg)
        if not ok then
            -- The index lists an older version than the one installed.
            if tostring(err):find("the newest version is already installed", 1, true) then
                print("skipping " .. pkg.spec .. ": Krew reports " .. installed .. " is already the newest")
                return
            end
            error(err, 0)
        end
    end)
end
