local wezterm = require("wezterm")
local act = wezterm.action

-- --- [COMPOSITION] ---------------------------------------------------------------------

local function apply_to_config(config, options)
    -- --- [WORKSPACES]

    local function spawn_command(workspace)
        return {
            args = {
                options.paths.zsh,
                "-lc",
                [[unset -m 'WEZTERM_*' 'TERM_PROGRAM*' '__HM_*' 'ZELLIJ*'; cd && exec "$@"]],
                "zsh",
                options.paths.zellij_attach,
                workspace,
            },
        }
    end

    local switch_to_workspace = wezterm.action_callback(function(window, pane, name)
        if name and name ~= "" then
            window:perform_action(act.SwitchToWorkspace({ name = name, spawn = spawn_command(name) }), pane)
        end
    end)

    config.default_prog = spawn_command(config.default_workspace).args

    -- --- [ZELLIJ]

    local function zellij_action(session, ...)
        return wezterm.run_child_process({ options.paths.zellij, "--session", session, "action", ... })
    end

    local function list_panes(session)
        local ok, stdout, stderr = zellij_action(session, "list-panes", "--json")
        assert(ok, stderr)
        return wezterm.serde.json_decode(stdout)
    end

    -- Zellij keeps the inner shells' OSC 7 to itself, so the focused pane's cwd comes from its own listing
    local function focused_cwd(session)
        local ok, stdout = zellij_action(session, "list-clients")
        local id = ok and (stdout:match("\n%s*%d+%s+(%S+)") or ""):match("^terminal_(%d+)$")
        if not id then
            return nil
        end
        local listed, panes = pcall(list_panes, session)
        for _, entry in ipairs(listed and panes or {}) do
            if not entry.is_plugin and tostring(entry.id) == id then
                return entry.pane_cwd
            end
        end
    end

    -- --- [FLOATS]

    local function show_float(command)
        local workspace = wezterm.mux.get_active_workspace()
        for _, window in ipairs(wezterm.mux.all_windows()) do
            if window:get_title() == command.id and window:get_workspace() == workspace then
                window:gui_window():focus()
                return
            end
            if window:get_title() == command.id and not command.per_workspace then
                window:set_workspace(workspace)
                return
            end
        end
        local _, _, window = wezterm.mux.spawn_window({ args = command.args, width = command.float.width, height = command.float.height })
        window:set_title(command.id)
    end

    -- --- [COMMAND_PALETTE]

    local open_with = {
        edit = function(path)
            wezterm.background_child_process({ options.paths.code, "--goto", path })
        end,
        open = wezterm.open_with,
    }

    local function resolve(window, pane, target)
        local home_path = target:match("^~(/.*)")
        if home_path then
            return wezterm.home_dir .. home_path
        end
        if target:find("^/") or target:find("^%a+://") then
            return target
        end
        local base = focused_cwd(window:active_workspace()) or assert(pane:get_current_working_dir(), "pane reported no working directory").file_path
        return base .. "/" .. target
    end

    local floats, palette = {}, {}
    for _, command in ipairs(options.commands) do
        local action = wezterm.action_callback(function()
            show_float(command)
        end)
        floats[command.id] = command.float
        table.insert(palette, {
            brief = command.label,
            icon = "md_dock_window",
            action = command.destructive and act.Confirmation({ message = "Run " .. command.label .. "?", action = action }) or action,
        })
    end
    for _, pattern in ipairs(options.quick_select) do
        local open = open_with[pattern.select]
        table.insert(palette, {
            brief = "quick select: " .. pattern.id,
            icon = "md_select_search",
            action = act.QuickSelectArgs({
                label = pattern.id,
                patterns = { pattern.regex },
                skip_action_on_paste = true,
                action = open and wezterm.action_callback(function(window, pane)
                    open(resolve(window, pane, window:get_selection_text_for_pane(pane)))
                end),
            }),
        })
    end

    -- --- [ATTENTION]

    local backoff, logged, workspace_count = {}, {}, 0

    local function notify(window, session, pane)
        local asks, attention, detail = options.asks, pane.attention, pane.attention.detail
        local kind = asks.kinds[detail.kind] or (detail.body and detail.title) or asks.sources[attention.source] or asks.other
        local text = detail.body or (attention.text ~= "" and attention.text)
        local place = string.format("%s · tab %d", session, pane.tab_position + 1)
        window:toast_notification(kind .. " · " .. pane.title, text and place .. " · " .. text or place)
    end

    local function poll_session(window, session, previous)
        if (backoff[session] or 0) > 0 then
            backoff[session] = backoff[session] - 1
            return previous
        end
        local ok, panes = pcall(list_panes, session)
        if not ok then
            local message = string.format("zellij list-panes %s: %s", session, panes)
            backoff[session] = 15
            if not logged[message] then
                logged[message] = true
                wezterm.log_error(message)
            end
            return previous
        end
        local current, newest = { notified = {} }, nil
        for _, pane in ipairs(panes) do
            local attention, id = pane.attention, tostring(pane.id)
            local asking = not pane.is_plugin and attention.status == "NeedsYou" and not attention.muted
            local unseen = asking and not previous.notified[id] and not attention.seen
            if asking and (previous.notified[id] or not attention.seen) then
                current.notified[id] = true
            end
            if asking and previous.focus == id then
                current.focus = id
            end
            if unseen then
                notify(window, session, pane)
            end
            if unseen and (not newest or attention.since_ms > newest.attention.since_ms) then
                newest = pane
            end
        end
        current.focus = newest and tostring(newest.id) or current.focus
        return current
    end

    local function poll_attention(window)
        local workspaces = wezterm.mux.get_workspace_names()
        if workspace_count ~= #workspaces then
            backoff, workspace_count = {}, #workspaces
        end
        local previous, current = wezterm.GLOBAL.attention or {}, {}
        for _, session in ipairs(workspaces) do
            current[session] = poll_session(window, session, previous[session] or { notified = {} })
        end
        wezterm.GLOBAL.attention = current
    end

    -- --- [EVENTS]

    local handlers = {
        ["gui-startup"] = function(cmd)
            local _, _, window = wezterm.mux.spawn_window(cmd or {})
            window:gui_window():maximize()
        end,
        ["format-window-title"] = function(tab, _, tabs)
            local workspace = wezterm.mux.get_window(tab.window_id):get_workspace()
            return string.format("%s — %d/%d", workspace, tab.tab_index + 1, #tabs)
        end,
        ["augment-command-palette"] = function()
            return palette
        end,
        ["window-config-reloaded"] = function(window, pane)
            local float = floats[window:mux_window():get_title()]
            if float then
                window:set_config_overrides({ window_background_opacity = float.opacity })
                window:perform_action(act.SetWindowLevel("AlwaysOnTop"), pane)
            end
        end,
        ["update-status"] = function(window)
            local windows = wezterm.gui.gui_windows()
            for _, gui in ipairs(windows) do
                if gui:is_focused() then
                    return
                end
            end
            if windows[1]:window_id() == window:window_id() then
                poll_attention(window)
            end
        end,
        ["window-focus-changed"] = function(window)
            backoff = {}
            local session = window:active_workspace()
            local record = (wezterm.GLOBAL.attention or {})[session]
            if window:is_focused() and record and record.focus and zellij_action(session, "focus-pane-id", record.focus) then
                record.focus = nil
            end
        end,
        ["spawn-window"] = function(window)
            wezterm.mux.spawn_window(spawn_command(window:active_workspace()))
        end,
        ["workspace-switch"] = function(window, pane)
            local choices = { { id = config.default_workspace, label = config.default_workspace } }
            for _, name in ipairs(wezterm.mux.get_workspace_names()) do
                if name ~= config.default_workspace then
                    table.insert(choices, { id = name, label = name })
                end
            end
            window:perform_action(act.InputSelector({ title = "workspaces", fuzzy = true, choices = choices, action = switch_to_workspace }), pane)
        end,
        ["workspace-new"] = function(window, pane)
            window:perform_action(
                act.PromptInputLine({ description = "New workspace name:", prompt = "workspace ❯ ", action = switch_to_workspace }),
                pane
            )
        end,
    }
    for name, handler in pairs(handlers) do
        wezterm.on(name, handler)
    end
end

-- --- [EXPORTS] -------------------------------------------------------------------------

return { apply_to_config = apply_to_config }
