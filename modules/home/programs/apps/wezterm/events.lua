local wezterm = require("wezterm")
local deck = require("deck")
local rows = require("rows")

local M = {}

-- Zellij attention → Notification Center while no WezTerm window is focused.
-- Workspace names are Zellij session names; `seen` asks never ping.
-- Every GUI window shows the active workspace, so its first window polls alone.
-- Ping and landing state sits in wezterm.GLOBAL (string keys), so a config reload keeps it.
-- An OSC 777 sender (detail.title beside detail.body) heads its banner in place of `notice`.
local KINDS = { Question = "question", Permission = "permission", Auth = "login" }
local SOURCES = { Bell = "bell", Notification = "notice", Watch = "watch" }
local polling = false
local logged = {}

local function report(message)
    if not logged[message] then
        logged[message] = true
        wezterm.log_error(message)
    end
end

local function zellij(session, ...)
    return wezterm.run_child_process({ rows.paths.zellij, "--session", session, "action", ... })
end

local function asks(session)
    local ok, out, err = zellij(session, "list-panes", "--json")
    if not ok then
        return nil, string.format("zellij list-panes of %s failed: %s", session, err)
    end
    local decoded, panes = pcall(wezterm.serde.json_decode, out)
    if not decoded then
        return nil, string.format("zellij list-panes of %s: %s", session, panes)
    end
    local found = {}
    for _, pane in ipairs(panes) do
        local a = pane.attention
        if not pane.is_plugin and a and a.status == "NeedsYou" and not a.muted then
            found[tostring(pane.id)] = { pane = pane, attention = a }
        end
    end
    return found
end

local function poller()
    local windows = wezterm.gui.gui_windows()
    for _, w in ipairs(windows) do
        if w:is_focused() then
            return nil
        end
    end
    return windows[1]
end

local function sweep(window, session, found, seen, target)
    local now, newest = {}, nil
    for id, ask in pairs(found) do
        local a, d = ask.attention, ask.attention.detail
        if seen[id] or not a.seen then
            now[id] = true
        end
        if not seen[id] and not a.seen then
            local kind = KINDS[d.kind] or (d.body and d.title) or SOURCES[a.source] or "input"
            local place = string.format("%s · tab %d", session, ask.pane.tab_position + 1)
            local text = d.body or (a.text ~= "" and a.text)
            window:toast_notification(string.format("%s · %s", kind, ask.pane.title), text and string.format("%s · %s", place, text) or place)
            if not newest or a.since_ms > found[newest].attention.since_ms then
                newest = id
            end
        end
    end
    return now, newest or (found[target] and target) or nil
end

local function ping(window)
    local lead = poller()
    if not lead or lead:window_id() ~= window:window_id() then
        return
    end
    local pinged = wezterm.GLOBAL.attention_pinged or {}
    local landing = wezterm.GLOBAL.attention_landing or {}
    local kept, landed = {}, {}
    for _, session in ipairs(wezterm.mux.get_workspace_names()) do
        local found, err = asks(session)
        if found then
            kept[session], landed[session] = sweep(window, session, found, pinged[session] or {}, landing[session])
        else
            report(err)
            kept[session], landed[session] = pinged[session], landing[session]
        end
    end
    wezterm.GLOBAL.attention_pinged = kept
    wezterm.GLOBAL.attention_landing = landed
end

local handlers = {
    ["gui-startup"] = function(cmd)
        local _, _, window = wezterm.mux.spawn_window(cmd or {})
        window:gui_window():maximize()
    end,

    ["format-window-title"] = function(tab, _, tabs)
        local ok, mux_window = pcall(wezterm.mux.get_window, tab.window_id)
        local workspace = ok and mux_window and mux_window:get_workspace() or wezterm.mux.get_active_workspace()
        return string.format("%s — %d/%d", workspace, tab.tab_index + 1, #tabs)
    end,

    ["augment-command-palette"] = function()
        return deck.palette
    end,

    ["update-status"] = function(window)
        -- set_*_status is what re-arms the status_update_interval timer.
        window:set_right_status("")
        if polling then
            return
        end
        polling = true
        local ok, err = pcall(ping, window)
        polling = false
        if not ok then
            report(tostring(err))
        end
    end,

    ["window-focus-changed"] = function(window)
        local session = window:active_workspace()
        local landing = wezterm.GLOBAL.attention_landing or {}
        local id = landing[session]
        if window:is_focused() and id and zellij(session, "focus-pane-id", "terminal_" .. id) then
            landing[session] = nil
            wezterm.GLOBAL.attention_landing = landing
        end
    end,
}

function M.apply()
    for name, handler in pairs(handlers) do
        wezterm.on(name, handler)
    end
end

return M
