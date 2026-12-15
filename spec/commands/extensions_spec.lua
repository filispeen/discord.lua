require("spec_helper")

local Bot = require("./commands/bot")
local enums = require("./core/enums")

local function write_file(path, content)
    local f, err = io.open(path, "w")
    assert(f, err)
    f:write(content)
    f:close()
end

local function make_tmp_dir(suffix)
    local dir = string.format("/tmp/discord_lua_cogs_%s_%d", suffix, math.random(100000, 999999))
    os.execute("rm -rf '" .. dir .. "' && mkdir -p '" .. dir .. "'")
    return dir
end

describe("Bot extensions", function()
    after_each(function()
        package.preload["test_extension"] = nil
        package.preload["failing_extension"] = nil
        package.preload["ext_alpha"] = nil
        package.preload["ext_beta"] = nil
        package.loaded["test_extension"] = nil
        package.loaded["failing_extension"] = nil
        package.loaded["ext_alpha"] = nil
        package.loaded["ext_beta"] = nil
    end)

    it("loads, unloads, and reloads setup registrations", function()
        local setups, teardowns = 0, 0
        package.preload["test_extension"] = function()
            return {
                setup = function(bot)
                    setups = setups + 1
                    bot:command("extension", function() return setups end)
                    return function()
                        teardowns = teardowns + 1
                    end
                end,
            }
        end
        local bot = Bot.new()
        bot:command("original", function() end)

        local extension = bot:load_extension("test_extension")

        assert.is_not_nil(extension)
        assert.equals(1, bot.commands.extension())
        assert.is_true(bot.extensions.test_extension ~= nil)

        assert.is_true(bot:unload_extension("test_extension"))
        assert.is_nil(bot.commands.extension)
        assert.is_not_nil(bot.commands.original)
        assert.equals(1, teardowns)

        bot:load_extension("test_extension")
        assert.equals(2, bot.commands.extension())
        assert.equals(2, setups)
    end)

    it("restores state when setup fails", function()
        package.preload["failing_extension"] = function()
            return {
                setup = function(bot)
                    bot:command("partial", function() end)
                    error("setup failure")
                end,
            }
        end
        local bot = Bot.new()

        assert.has_error(function()
            bot:load_extension("failing_extension")
        end)
        assert.is_nil(bot.commands.partial)
        assert.is_nil(bot.extensions.failing_extension)
    end)

    it("unloads one extension without harming sibling extensions", function()
        local hits = {}
        package.preload["ext_alpha"] = function()
            return {
                setup = function(bot)
                    bot:command("alpha_cmd", function() table.insert(hits, "alpha_cmd") end)
                    bot:slash_command("alpha_slash", { description = "Alpha", callback = function() table.insert(hits, "alpha_slash") end })
                    bot:on("READY", function() table.insert(hits, "alpha_ready") end)
                    bot:interaction("alpha:*", function() table.insert(hits, "alpha_btn") end)
                end,
            }
        end
        package.preload["ext_beta"] = function()
            return {
                setup = function(bot)
                    bot:command("beta_cmd", function() table.insert(hits, "beta_cmd") end)
                    bot:slash_command("beta_slash", { description = "Beta", callback = function() table.insert(hits, "beta_slash") end })
                    bot:on("READY", function() table.insert(hits, "beta_ready") end)
                    bot:interaction("beta:*", function() table.insert(hits, "beta_btn") end)
                end,
            }
        end

        local bot = Bot.new()
        bot:load_extension("ext_alpha")
        bot:load_extension("ext_beta")

        assert.is_true(bot:unload_extension("ext_alpha"))

        assert.is_nil(bot.commands.alpha_cmd)
        assert.is_nil(bot.command_tree:get("alpha_slash"))
        assert.is_not_nil(bot.commands.beta_cmd)
        assert.is_not_nil(bot.command_tree:get("beta_slash"))

        bot:emit("READY", {})
        bot:dispatch_interaction({
            id = "1", token = "t1", type = 3,
            data = { custom_id = "alpha:1" },
        })
        bot:dispatch_interaction({
            id = "2", token = "t2", type = 3,
            data = { custom_id = "beta:1" },
        })

        assert.same({ "beta_ready", "beta_btn" }, hits)
    end)
end)

describe("Bot:load_cogs and Bot:reload_cog", function()
    local tmp_dir

    after_each(function()
        if tmp_dir then
            os.execute("rm -rf '" .. tmp_dir .. "'")
            tmp_dir = nil
        end
    end)

    it("loads declarative cogs and legacy extensions, skipping underscore files", function()
        tmp_dir = make_tmp_dir("mix")
        write_file(tmp_dir .. "/_util.lua", "error('should be skipped')")
        write_file(tmp_dir .. "/notes.txt", "not lua")
        write_file(tmp_dir .. "/a_declarative.lua", [[
local discord = require("init")
return discord.cog("DeclCog", {
    slash = {
        ping_decl = {
            description = "Declarative ping",
            run = function(self, ctx) return "v1" end,
        },
    },
    commands = {
        decl = function() return "decl-v1" end,
    },
})
]])
        write_file(tmp_dir .. "/b_legacy_ext.lua", [[
return {
    setup = function(bot)
        bot:command("legacy_ext_cmd", function() return "ext-ok" end)
    end,
}
]])

        local bot = Bot.new()
        local loaded = bot:load_cogs(tmp_dir)

        assert.equals(2, #loaded)
        assert.is_not_nil(bot.cogs.DeclCog)
        assert.is_not_nil(bot.command_tree:get("ping_decl"))
        assert.equals("decl-v1", bot.commands.decl())
        assert.equals("ext-ok", bot.commands.legacy_ext_cmd())

        -- Modify declarative cog on disk and reload it
        write_file(tmp_dir .. "/a_declarative.lua", [[
local discord = require("init")
return discord.cog("DeclCog", {
    slash = {
        ping_decl_v2 = {
            description = "Declarative ping v2",
            run = function(self, ctx) return "v2" end,
        },
    },
    commands = {
        decl = function() return "decl-v2" end,
    },
})
]])

        local reloaded = bot:reload_cog("DeclCog")
        assert.is_not_nil(reloaded)
        assert.is_nil(bot.command_tree:get("ping_decl"))
        assert.is_not_nil(bot.command_tree:get("ping_decl_v2"))
        assert.equals("decl-v2", bot.commands.decl())
        -- Sibling extension unaffected
        assert.equals("ext-ok", bot.commands.legacy_ext_cmd())
    end)

    it("throws a clear error on broken cog files or missing directory", function()
        tmp_dir = make_tmp_dir("broken")
        write_file(tmp_dir .. "/bad.lua", "return 123")

        local bot = Bot.new()
        assert.has_error(function()
            bot:load_cogs(tmp_dir)
        end)

        assert.has_error(function()
            bot:load_cogs(tmp_dir .. "/does_not_exist")
        end)
    end)

    it("rolls back reload_cog on syntax error, non-cog return, or add_cog failure without losing active cog", function()
        tmp_dir = make_tmp_dir("rollback")
        local path = tmp_dir .. "/mod.lua"
        write_file(path, [[
local discord = require("init")
return discord.cog("SafeCog", {
    commands = { safe = function() return "v1" end },
})
]])

        local bot = Bot.new()
        bot:load_cogs(tmp_dir)
        assert.equals("v1", bot.commands.safe())

        -- 1. Syntax error
        write_file(path, "return function(")
        assert.has_error(function() bot:reload_cog("SafeCog") end)
        assert.is_not_nil(bot.cogs.SafeCog)
        assert.equals("v1", bot.commands.safe())

        -- 2. Non-cog return
        write_file(path, "return { not_a_cog = true }")
        assert.has_error(function() bot:reload_cog("SafeCog") end)
        assert.is_not_nil(bot.cogs.SafeCog)
        assert.equals("v1", bot.commands.safe())

        -- 3. add_cog failure (invalid component handler)
        write_file(path, [[
local discord = require("init")
return discord.cog("SafeCog", {
    commands = { safe = function() return "v2" end },
    components = { bad = "not-a-function" },
})
]])
        assert.has_error(function() bot:reload_cog("SafeCog") end)
        assert.is_not_nil(bot.cogs.SafeCog)
        assert.equals("v1", bot.commands.safe())
    end)

    it("supports reload_extension for extensions loaded via load_cogs", function()
        tmp_dir = make_tmp_dir("ext_reload")
        local path = tmp_dir .. "/ext1.lua"
        write_file(path, [[
return {
    setup = function(bot)
        bot:command("ext_ver", function() return "ext-v1" end)
    end,
}
]])

        local bot = Bot.new()
        local loaded = bot:load_cogs(tmp_dir)
        assert.equals(1, #loaded)
        local ext_name = loaded[1]
        assert.equals("ext-v1", bot.commands.ext_ver())

        write_file(path, [[
return {
    setup = function(bot)
        bot:command("ext_ver", function() return "ext-v2" end)
    end,
}
]])
        bot:reload_extension(ext_name)
        assert.equals("ext-v2", bot.commands.ext_ver())
    end)

    it("handles Luvit require via uv.cwd() and 'No such module' errors cleanly", function()
        tmp_dir = make_tmp_dir("luvit_req")
        local sub_dir = tmp_dir .. "/cogs"
        os.execute("mkdir -p '" .. sub_dir .. "'")
        write_file(sub_dir .. "/music.lua", "error('should not use loadfile when Luvit require succeeds')")

        local saved_mock_luv = package.loaded["mock_luv"]
        local abs_target = sub_dir .. "/music.lua"
        local load_count = 0
        package.loaded["mock_luv"] = {
            cwd = function() return tmp_dir end,
        }
        package.preload[abs_target] = function()
            load_count = load_count + 1
            local discord = require("init")
            return discord.cog("LuvitMusic", {
                commands = { luvit_ver = function() return "v" .. tostring(load_count) end },
            })
        end

        -- Simulate Luvit's relative dir call from cwd
        local saved_fs = package.loaded["fs"]
        package.loaded["fs"] = {
            readdirSync = function() return { "music.lua" } end,
        }

        local ok, err = pcall(function()
            local bot = Bot.new()
            local loaded = bot:load_cogs("./cogs")
            assert.same({ "LuvitMusic" }, loaded)
            assert.equals("v1", bot.commands.luvit_ver())

            bot:reload_cog("LuvitMusic")
            assert.equals("v2", bot.commands.luvit_ver())
        end)

        package.loaded["fs"] = saved_fs
        package.loaded["mock_luv"] = saved_mock_luv
        package.preload[abs_target] = nil
        package.loaded[abs_target] = nil
        assert.is_true(ok, tostring(err))
    end)
end)
