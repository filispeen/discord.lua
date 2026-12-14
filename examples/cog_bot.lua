-- examples/cog_bot.lua
-- Example: Modular bot using declarative cogs, discord.option builders,
-- state-aware ctx:reply, permission checks, wildcard component/modal patterns,
-- and repeating cog tasks.

local discord = require("discord.lua")
local opt = discord.option

local bot = discord.Bot({
    intents = { "GUILDS" },
    prefix = "!",
    auto_sync_commands = true,
})

local moderation_cog = discord.cog("Moderation", {
    checks = { discord.checks.guild_only() },

    slash = {
        echo = {
            description = "Echoes text with an interactive confirm button",
            options = {
                opt.string("text", "Text to echo", { required = true, min = 1, max = 200 }),
                opt.string("preset", "Optional preset tag"),
            },
            autocomplete = {
                preset = function(self, ctx)
                    local q = tostring(ctx.value or ""):lower()
                    local items = { "info", "warning", "announcement" }
                    local out = {}
                    for _, item in ipairs(items) do
                        if item:find(q, 1, true) then
                            table.insert(out, { name = item, value = item })
                        end
                    end
                    return out
                end,
            },
            run = function(self, ctx)
                local text = ctx:require_arg("text")
                local preset = ctx:get_arg("preset", "info")
                local view = discord.ui.View.new()
                view:add(discord.ui.Button.new({
                    label = "Acknowledge",
                    custom_id = "mod:ack:" .. tostring(ctx.author and ctx.author.id or "0"),
                }))
                ctx:reply("[" .. preset .. "] " .. text, { view = view })
            end,
        },
        announce = {
            description = "Posts an announcement (requires Manage Guild)",
            permissions = discord.Permissions.MANAGE_GUILD,
            options = {
                opt.string("title", "Announcement title", { required = true }),
            },
            run = function(self, ctx)
                if not ctx:has_permissions(discord.Permissions.MANAGE_GUILD) then
                    return ctx:reply("You need Manage Guild permission.", { ephemeral = true })
                end
                ctx:defer({ ephemeral = true })
                local embed = discord.Embed.new({
                    title = ctx:require_arg("title"),
                    description = "Sent via declarative cog",
                })
                -- ctx:reply automatically edits the deferred response
                ctx:reply({ embeds = { embed } })
            end,
        },
    },

    groups = {
        config = {
            description = "Server configuration",
            commands = {
                show = {
                    description = "Show current configuration",
                    run = function(self, ctx)
                        ctx:reply("Prefix: `" .. tostring(self.bot.prefix) .. "`", { ephemeral = true })
                    end,
                },
            },
        },
    },

    components = {
        ["mod:ack:*"] = function(self, ctx)
            local author_id = ctx.match
            ctx:reply("Acknowledged by <@" .. tostring(author_id) .. ">", { ephemeral = true })
        end,
    },

    events = {
        ready = {
            once = true,
            run = function(self)
                print(self.name .. " cog is ready!")
            end,
        },
    },

    tasks = {
        heartbeat = {
            minutes = 5,
            auto_start = false,
            run = function(self)
                print("[" .. self.name .. "] periodic check")
            end,
        },
    },
})

bot:add_cog(moderation_cog)

-- Or load an entire directory of cog / extension files automatically:
-- bot:load_cogs("./cogs")
-- bot:reload_cog("Moderation")

bot:run(os.getenv("TOKEN") or "YOUR_BOT_TOKEN")
