-- lib/commands/checks.lua
-- Command checks for ext.commands
local permission = require("../models/permission")
local M = {}

-- Helper to extract id from author (handles both string and table)
local function extract_id_from_author(ctx)
    local author = ctx.author
    if type(author) == "table" then
        if type(author.id) == "table" then
            return author.id.id or author.id.username or author.id.global_name
        end
        return author.id
    end
    return author
end

-- Helper to extract id from guild
local function extract_id_from_guild(ctx)
    local guild = ctx.guild
    if type(guild) == "table" then
        if type(guild.id) == "table" then
            return guild.id.id or guild.id.name
        end
        return guild.id
    end
    return guild or ctx.guild_id
end

local function author_has_role(ctx, predicate)
    local guild_id = extract_id_from_guild(ctx)
    if not guild_id or not ctx.bot then
        return false
    end
    local author_id = extract_id_from_author(ctx)
    local member = ctx.bot.members and ctx.bot:get_member(guild_id, author_id) or ctx.bot:get_member(author_id)
    local member_roles = member and member.roles or (type(ctx.author) == "table" and ctx.author.roles) or {}

    local role_ids = {}
    for _, role in ipairs(member_roles) do
        if type(role) == "table" then
            table.insert(role_ids, role.id or role.name)
        else
            table.insert(role_ids, role)
        end
    end

    for _, role_id in ipairs(role_ids) do
        local role = ctx.bot.roles and ctx.bot:get_role(guild_id, role_id) or ctx.bot:get_role(role_id)
        if role and predicate(role) then
            return true
        end
    end
    return false
end

-- Base check class
M.Check = function(name, fn)
    return {
        name = name,
        func = fn,
    }
end

-- Owner check
function M.owner(_func)
    return M.Check("owner", function(ctx)
        if not ctx.bot or not ctx.bot.owner_id then
            return false
        end
        local author_id = extract_id_from_author(ctx)
        if author_id ~= nil then
            return author_id == ctx.bot.owner_id
        end
        local member = ctx.bot.get_member and ctx.bot:get_member(author_id)
        local member_id = member and (member.id or (member.user and member.user.id))
        return member_id ~= nil and member_id == ctx.bot.owner_id
    end)
end

-- Admin check
function M.admin(_func)
    return M.Check("admin", function(ctx)
        return author_has_role(ctx, function(role)
            return role.admin or (role.permissions and permission.has_permission(role.permissions, permission.ADMINISTRATOR))
        end)
    end)
end

-- Staff check
function M.staff(_func)
    return M.Check("staff", function(ctx)
        return author_has_role(ctx, function(role)
            return role.staff or role.name == "Staff"
        end)
    end)
end

-- Mod check
function M.mod(_func)
    return M.Check("mod", function(ctx)
        return author_has_role(ctx, function(role)
            return role.mod or role.name == "Mod"
        end)
    end)
end

-- User check
function M.user(user_id, _func)
    return M.Check("user", function(ctx)
        return extract_id_from_author(ctx) == user_id
    end)
end

-- Guild check
function M.guild(guild_id, _func)
    return M.Check("guild", function(ctx)
        local gid = extract_id_from_guild(ctx)
        if not gid then
            return false
        end
        return gid == guild_id
    end)
end

-- Guild-only check
function M.guild_only()
    return M.Check("guild_only", function(ctx)
        return extract_id_from_guild(ctx) ~= nil
    end)
end

-- Permission check (accepts permission name, numeric bitmask, or array)
function M.has_permissions(perm)
    return M.Check("has_permissions", function(ctx)
        if type(ctx.has_permissions) == "function" then
            return ctx:has_permissions(perm)
        end
        local member_perms = ctx.member_permissions or (ctx.member and ctx.member.permissions)
        if member_perms ~= nil then
            return permission.check_permissions(member_perms, perm)
        end
        return false
    end)
end

-- Bot check
function M.bot(_func)
    return M.Check("bot", function(ctx)
        if not ctx.bot then
            return false
        end
        return true
    end)
end

-- Raw check
function M.raw(_func)
    return M.Check("raw", function()
        return true
    end)
end

return M
