local wezterm = require("wezterm")
local act = wezterm.action

-- --- [COMPOSITION] ---------------------------------------------------------------------

local M = {}

function M.setup(config, data)
    wezterm.GLOBAL.floats = wezterm.GLOBAL.floats or {}

    local function session_args(name)
        local launch = [[unset -m 'WEZTERM_*' 'TERM_PROGRAM*' '__HM_*' 'ZELLIJ*'; cd && exec "$@"]]
        return { data.paths.zsh, "-lc", launch, "zsh", data.paths.zellij_attach, name }
    end

    local function float_key(cmd)
        if cmd.scope == "workspace" then
            return cmd.id .. "@" .. wezterm.mux.get_active_workspace()
        end
        return cmd.id
    end

    local function focus_float(cmd)
        local window_id = wezterm.GLOBAL.floats[float_key(cmd)]
        if not window_id then
            return false
        end
        local ok, mux_window = pcall(wezterm.mux.get_window, window_id)
        if not ok or not mux_window then
            return false
        end
        local gui = mux_window:gui_window()
        if not gui then
            return false
        end
        mux_window:set_workspace(wezterm.mux.get_active_workspace())
        gui:focus()
        return true
    end

    local function spawn_float(cmd)
        if focus_float(cmd) then
            return
        end
        local float = cmd.float
        local ok, spawned, pane, window = pcall(wezterm.mux.spawn_window, {
            args = cmd.args,
            width = float.width,
            height = float.height,
        })
        if not ok then
            wezterm.log_error("float spawn failed: " .. tostring(spawned))
            return
        end
        local gui = window and window:gui_window()
        if gui then
            gui:set_config_overrides({
                window_background_opacity = float.opacity,
            })
            gui:perform_action(act.SetWindowLevel("AlwaysOnTop"), pane)
        end
        if window then
            wezterm.GLOBAL.floats[float_key(cmd)] = window:window_id()
        end
    end

    local function command_action(cmd)
        local action = wezterm.action_callback(function()
            spawn_float(cmd)
        end)
        if cmd.destructive then
            return act.Confirmation({ message = "Run " .. cmd.label .. "?", action = action })
        end
        return action
    end

    local function resolve(pane, target)
        if target:sub(1, 2) == "~/" then
            return wezterm.home_dir .. target:sub(2)
        end
        if target:sub(1, 1) == "/" or target:match("^%a+://") then
            return target
        end
        local cwd = pane:get_current_working_dir()
        if not cwd then
            wezterm.log_error("focused pane reported no working directory")
            return nil
        end
        return cwd.file_path .. "/" .. target
    end

    local select_kinds = {
        edit = function(pane, sel)
            local file, position = sel:match("^([^:]+)(:%d.*)$")
            local path = file and resolve(pane, file)
            if path then
                wezterm.background_child_process({ data.paths.code, "--goto", path .. position })
            end
        end,
        open = function(pane, sel)
            local target = resolve(pane, sel)
            if target then
                wezterm.open_with(target)
            end
        end,
    }

    local function select_action(row)
        local kind = select_kinds[row.select]
        if not kind then
            return nil
        end
        return wezterm.action_callback(function(window, pane)
            kind(pane, window:get_selection_text_for_pane(pane))
        end)
    end

    local function workspace_choices()
        local choices = { { id = config.default_workspace, label = config.default_workspace } }
        for _, name in ipairs(wezterm.mux.get_workspace_names()) do
            if name ~= config.default_workspace then
                choices[#choices + 1] = { id = name, label = name }
            end
        end
        return choices
    end

    local function switch_workspace(window, pane, name)
        local spawn = { args = session_args(name), cwd = wezterm.home_dir }
        window:perform_action(act.SwitchToWorkspace({ name = name, spawn = spawn }), pane)
    end

    local pick_workspace = wezterm.action_callback(function(win, p, id)
        if id then
            switch_workspace(win, p, id)
        end
    end)

    local palette = {}
    for _, cmd in ipairs(data.commands) do
        palette[#palette + 1] = { brief = cmd.label, icon = "md_dock_window", action = command_action(cmd) }
    end
    for _, pattern in ipairs(data.quick_select) do
        local action = select_action(pattern)
        palette[#palette + 1] = {
            brief = "quick select: " .. pattern.id,
            icon = "md_select_search",
            action = act.QuickSelectArgs({
                label = pattern.id,
                patterns = { pattern.regex },
                action = action,
                skip_action_on_paste = action and true or nil,
            }),
        }
    end

    -- --- [ATTENTION_POLLER] ------------------------------------------------------------

    local logged = {}
    local backoff = {}
    local last_workspace_count = nil

    local function report(message)
        if not logged[message] then
            logged[message] = true
            wezterm.log_error(message)
        end
    end

    local function zellij(session, ...)
        return wezterm.run_child_process({ data.paths.zellij, "--session", session, "action", ... })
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
            local a, d = ask.attention, ask.attention.detail or {}
            if seen[id] or not a.seen then
                now[id] = true
            end
            if not seen[id] and not a.seen then
                local kind = data.asks.kinds[d.kind] or (d.body and d.title) or data.asks.sources[a.source] or data.asks.other
                local place = string.format("%s · tab %d", session, (ask.pane.tab_position or 0) + 1)
                local text = d.body or (a.text ~= "" and a.text)
                window:toast_notification(
                    string.format("%s · %s", kind, ask.pane.title or ""),
                    text and string.format("%s · %s", place, text) or place
                )
                if not newest or (a.since_ms or 0) > (found[newest].attention.since_ms or 0) then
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
        local workspaces = wezterm.mux.get_workspace_names()
        if last_workspace_count ~= #workspaces then
            backoff = {}
            last_workspace_count = #workspaces
        end
        local pinged = wezterm.GLOBAL.attention_pinged or {}
        local landing = wezterm.GLOBAL.attention_landing or {}
        local kept, landed = {}, {}
        for _, session in ipairs(workspaces) do
            local skip = backoff[session] or 0
            if skip > 0 then
                backoff[session] = skip > 1 and (skip - 1) or nil
                kept[session], landed[session] = pinged[session], landing[session]
            else
                local found, err = asks(session)
                if found then
                    backoff[session] = nil
                    kept[session], landed[session] = sweep(window, session, found, pinged[session] or {}, landing[session])
                else
                    report(err)
                    backoff[session] = 15
                    kept[session], landed[session] = pinged[session], landing[session]
                end
            end
        end
        wezterm.GLOBAL.attention_pinged = kept
        wezterm.GLOBAL.attention_landing = landed
    end

    -- --- [EVENTS] ----------------------------------------------------------------------

    config.default_prog = session_args(config.default_workspace)

    local polling = false
    local handlers = {
        ["gui-startup"] = function(cmd)
            local _, _, window = wezterm.mux.spawn_window(cmd or {})
            local gui = window and window:gui_window()
            if gui then
                gui:maximize()
            end
        end,

        ["format-window-title"] = function(tab, _, tabs)
            local ok, mux_window = pcall(wezterm.mux.get_window, tab.window_id)
            local workspace = ok and mux_window and mux_window:get_workspace() or wezterm.mux.get_active_workspace()
            return string.format("%s — %d/%d", workspace, tab.tab_index + 1, #tabs)
        end,

        ["augment-command-palette"] = function()
            return palette
        end,

        ["update-status"] = function(window)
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
            backoff = {}
            local session = window:active_workspace()
            local landing = wezterm.GLOBAL.attention_landing
            local id = landing and landing[session]
            if window:is_focused() and id and zellij(session, "focus-pane-id", "terminal_" .. id) then
                landing[session] = nil
            end
        end,

        ["spawn-window"] = function(window)
            local ws = window:active_workspace()
            wezterm.mux.spawn_window({ workspace = ws, args = session_args(ws) })
        end,

        ["workspace-switch"] = function(window, pane)
            window:perform_action(
                act.InputSelector({
                    title = "workspaces",
                    fuzzy = true,
                    choices = workspace_choices(),
                    action = pick_workspace,
                }),
                pane
            )
        end,

        ["workspace-new"] = function(window, pane)
            window:perform_action(
                act.PromptInputLine({
                    description = "New workspace name:",
                    prompt = "workspace ❯ ",
                    action = wezterm.action_callback(function(win, p, line)
                        if line and line ~= "" then
                            switch_workspace(win, p, line)
                        end
                    end),
                }),
                pane
            )
        end,
    }

    for name, handler in pairs(handlers) do
        wezterm.on(name, handler)
    end
end

-- --- [EXPORTS] -------------------------------------------------------------------------

return M
