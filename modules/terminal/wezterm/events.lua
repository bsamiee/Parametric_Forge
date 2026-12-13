local wezterm = require("wezterm")
local act = wezterm.action

-- --- [LAUNCH_ENVIRONMENT] --------------------------------------------------------------

-- Clean new children before login startup, leaving the environment of attached sessions alone.
local launch_environment = [=[
    unset -m 'WEZTERM_*' 'TERM_PROGRAM*' '__HM_*'
    unset ZELLIJ ZELLIJ_PANE_ID ZELLIJ_SESSION_NAME ZELLIJ_SESSION_ID
    if [[ $CODEX_CI == 1 ]]; then
        if [[ $1 == inherit && $NO_COLOR == 1 && $LC_ALL == C.UTF-8 &&
              $PAGER == cat && $GIT_PAGER == cat && $GH_PAGER == cat ]]; then
            unset NO_COLOR
        fi
        unset CODEX_CI CODEX_SESSION_ID CODEX_THREAD_ID CODEX_TOOL_CALL_ID
        [[ $GIT_PAGER == cat ]] && unset GIT_PAGER
        [[ $GH_PAGER == cat ]] && unset GH_PAGER
        [[ $PAGER == cat ]] && unset PAGER
    fi
    shift
    exec "$@"
]=]

-- --- [COMPOSITION] ---------------------------------------------------------------------

local function apply_to_config(config, options)
    -- --- [WORKSPACES]

    local zsh_path = options.paths.zsh
    local color_origin = (config.set_environment_variables or {}).NO_COLOR == nil and "inherit" or "configured"
    local function managed_args(...)
        return { zsh_path, "-fc", launch_environment, "zsh", color_origin, ... }
    end

    local function zellij(...)
        return wezterm.run_child_process({ options.paths.zellij, ... })
    end

    local default_prog = config.default_prog
    local function spawn_command(workspace)
        local args = default_prog or managed_args(
            zsh_path, "-lc", 'cd && exec "$@"', "zsh",
            options.paths.zellij, "attach", "--create", "--", workspace
        )
        return { args = args }
    end

    local switch_to_workspace = wezterm.action_callback(function(window, pane, name)
        if name and name ~= "" then
            window:perform_action(act.SwitchToWorkspace({ name = name, spawn = spawn_command(name) }), pane)
        end
    end)

    config.default_prog = spawn_command(config.default_workspace).args

    local function workspace_choices()
        local choices, seen = {}, {}
        local function add(name)
            if not seen[name] then
                choices[#choices + 1] = { id = name, label = name }
                seen[name] = true
            end
        end
        add(config.default_workspace)
        for _, name in ipairs(wezterm.mux.get_workspace_names()) do
            add(name)
        end
        if not default_prog then
            local ok, stdout = zellij("list-sessions", "--short")
            if ok then
                for name in stdout:gmatch("[^\n]+") do
                    add(name)
                end
            end
        end
        return choices
    end

    -- --- [ZELLIJ]

    local function zellij_action(session, ...)
        return zellij("--session", session, "action", ...)
    end

    local function list_panes(session)
        local ok, stdout, stderr = zellij_action(session, "list-panes", "--json")
        assert(ok, stderr)
        return wezterm.serde.json_decode(stdout)
    end

    -- --- [FLOATS]

    local function float_id(window_id)
        return (wezterm.GLOBAL.float_windows or {})[tostring(window_id)]
    end

    local function configure_float(window, pane, float)
        local overrides = window:get_config_overrides() or {}
        if overrides.window_background_opacity ~= float.opacity then
            overrides.window_background_opacity = float.opacity
            window:set_config_overrides(overrides)
        end
        window:perform_action(act.SetWindowLevel("AlwaysOnTop"), pane)
    end

    local function show_float(command)
        local workspace = wezterm.mux.get_active_workspace()
        local known = wezterm.GLOBAL.float_windows or {}
        local live, found = {}, nil
        for _, window in ipairs(wezterm.mux.all_windows()) do
            local key = tostring(window:window_id())
            local id = known[key]
            live[key] = id
            if id == command.id and (window:get_workspace() == workspace or not command.per_workspace) then
                found = window
            end
        end
        wezterm.GLOBAL.float_windows = live
        if found then
            if found:get_workspace() ~= workspace then
                found:set_workspace(workspace)
            end
            found:gui_window():focus()
            return
        end
        local _, pane, window = wezterm.mux.spawn_window({
            args = managed_args(table.unpack(command.args)),
            width = command.float.width,
            height = command.float.height,
        })
        wezterm.GLOBAL.float_windows[tostring(window:window_id())] = command.id
        window:set_title(command.id)
        configure_float(window:gui_window(), pane, command.float)
    end

    -- --- [COMMAND_PALETTE]

    local open_with = {
        edit = function(path)
            wezterm.background_child_process({ options.paths.code, "--goto", path })
        end,
        open = wezterm.open_with,
    }

    local function resolve(pane, target)
        local home_path = target:match("^~(/.*)")
        if home_path then
            return wezterm.home_dir .. home_path
        end
        if target:find("^/") or target:find("^%a+://") then
            return target
        end
        local cwd = assert(pane:get_current_working_dir(), "pane reported no working directory")
        assert(cwd.scheme == "file", "pane working directory is not a file URL")
        return cwd.file_path .. "/" .. target
    end

    local floats, palette = {}, {}
    for _, command in ipairs(options.commands) do
        local action = wezterm.action_callback(function()
            show_float(command)
        end)
        floats[command.id] = command.float
        if command.destructive then
            action = act.Confirmation({ message = "Run " .. command.label .. "?", action = action })
        end
        table.insert(palette, {
            brief = command.label,
            icon = "md_dock_window",
            action = action,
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
                    open(resolve(pane, window:get_selection_text_for_pane(pane)))
                end),
            }),
        })
    end

    -- --- [ATTENTION]

    local backoff, logged = {}, {}

    local function needs_you(pane)
        local attention = pane.attention
        return not pane.is_plugin and attention.status == "NeedsYou" and not attention.muted and not attention.seen
    end

    local function is_blurred(windows)
        for _, gui in ipairs(windows) do
            if gui:is_focused() then
                return false
            end
        end
        return true
    end

    local function notify(window, session, pane)
        local asks, attention, detail = options.asks, pane.attention, pane.attention.detail
        local notification = detail.body and detail.title
        local kind = asks.kinds[detail.kind] or notification or asks.sources[attention.source] or asks.other
        local text = detail.body or (attention.text ~= "" and attention.text)
        local place = string.format("%s · tab %d", session, pane.tab_position + 1)
        window:toast_notification(kind .. " · " .. pane.title, text and place .. " · " .. text or place)
    end

    local function poll_session(window, session)
        if (backoff[session] or 0) > 0 then
            backoff[session] = backoff[session] - 1
            return
        end
        local ok, panes = pcall(list_panes, session)
        if not ok then
            local message = string.format("zellij list-panes %s: %s", session, panes)
            backoff[session] = 15
            if logged[session] ~= message then
                logged[session] = message
                wezterm.log_error(message)
            end
            return
        end
        if not is_blurred(wezterm.gui.gui_windows()) then
            return
        end
        logged[session] = nil
        local previous = wezterm.GLOBAL.attention[session] or { notified = {} }
        local current, newest = { notified = {} }, nil
        for _, pane in ipairs(panes) do
            if needs_you(pane) then
                local id, since = tostring(pane.id), pane.attention.since_ms
                current.notified[id] = since
                if previous.focus == id then
                    current.focus = id
                end
                if previous.notified[id] ~= since then
                    notify(window, session, pane)
                    if not newest or since > newest.attention.since_ms then
                        newest = pane
                    end
                end
            end
        end
        current.focus = newest and tostring(newest.id) or current.focus
        wezterm.GLOBAL.attention[session] = current
    end

    local function poll_attention(window)
        local workspaces = wezterm.mux.get_workspace_names()
        local previous, retained = wezterm.GLOBAL.attention or {}, {}
        for _, session in ipairs(workspaces) do
            retained[session] = previous[session]
        end
        wezterm.GLOBAL.attention = retained
        for _, session in ipairs(workspaces) do
            if not is_blurred(wezterm.gui.gui_windows()) then
                return
            end
            poll_session(window, session)
        end
    end

    local function focus_attention(window)
        local session = window:active_workspace()
        local records = wezterm.GLOBAL.attention or {}
        local record = records[session]
        if not record or not record.focus then
            return
        end
        local ok, panes = pcall(list_panes, session)
        if not ok or not window:is_focused() or window:active_workspace() ~= session then
            return
        end
        local id = record.focus
        local since = record.notified[id]
        for _, pane in ipairs(panes) do
            if tostring(pane.id) == id and pane.attention.since_ms == since and needs_you(pane) then
                if not zellij_action(session, "focus-pane-id", id) then
                    return
                end
                break
            end
        end
        local current = wezterm.GLOBAL.attention[session]
        if current and current.focus == id and current.notified[id] == since then
            wezterm.GLOBAL.attention[session].focus = nil
        end
    end

    -- --- [EVENTS]

    local handlers = {
        ["gui-startup"] = function(cmd)
            local _, _, window = wezterm.mux.spawn_window(cmd or {})
            window:gui_window():maximize()
        end,
        ["format-window-title"] = function(tab, _, tabs)
            -- Floats carry the title show_float sets; other windows keep the empty default
            if tab.window_title ~= "" then
                return tab.window_title
            end
            local workspace = wezterm.mux.get_window(tab.window_id):get_workspace()
            return string.format("%s — %d/%d", workspace, tab.tab_index + 1, #tabs)
        end,
        ["augment-command-palette"] = function()
            return palette
        end,
        ["window-config-reloaded"] = function(window, pane)
            local float = floats[float_id(window:window_id())]
            if float then
                configure_float(window, pane, float)
            end
        end,
        ["update-status"] = function(window)
            if default_prog then
                return
            end
            local windows = wezterm.gui.gui_windows()
            if windows[1] and windows[1]:window_id() == window:window_id() and is_blurred(windows) then
                poll_attention(window)
            end
        end,
        ["window-focus-changed"] = function(window)
            if not default_prog and window:is_focused() and not float_id(window:window_id()) then
                backoff = {}
                focus_attention(window)
            end
        end,
        ["spawn-window"] = function(window)
            wezterm.mux.spawn_window(spawn_command(window:active_workspace()))
        end,
        ["workspace-switch"] = function(window, pane)
            local selector = act.InputSelector({
                title = "workspaces",
                fuzzy = true,
                choices = workspace_choices(),
                action = switch_to_workspace,
            })
            window:perform_action(selector, pane)
        end,
        ["workspace-new"] = function(window, pane)
            window:perform_action(
                act.PromptInputLine({
                    description = "New workspace name:",
                    prompt = "workspace ❯ ",
                    action = switch_to_workspace,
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

return { apply_to_config = apply_to_config }
