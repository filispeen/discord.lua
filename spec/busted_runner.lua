local core_loader = require("busted.core")
local failed = 0

package.loaded["busted.core"] = function(...)
    local instance = core_loader(...)
    instance.subscribe({ "failure" }, function(element, _parent, message)
        failed = failed + 1
        if io and io.stderr then
            io.stderr:write("\nFAILURE: ", tostring(element and element.name or ""), "\n", tostring(message), "\n")
        end
    end)
    instance.subscribe({ "error" }, function(element, _parent, message)
        failed = failed + 1
        if io and io.stderr then
            io.stderr:write("\nERROR: ", tostring(element and element.name or ""), "\n", tostring(message), "\n")
        end
    end)
    return instance
end

require("busted.runner")({ standalone = false })

if io and io.stdout then io.stdout:flush() end
if io and io.stderr then io.stderr:flush() end
if failed > 0 then
    os.exit(1)
end
