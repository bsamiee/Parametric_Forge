local wezterm = require("wezterm")
local act = wezterm.action

-- --- [LAUNCH_ENVIRONMENT] --------------------------------------------------------------

-- New children drop terminal, Zellij, Home Manager and agent state the GUI inherited; attached sessions keep theirs
local launch_environment = [=[
    unset -m 'WEZTERM_*' 'TERM_PROGRAM*' '__HM_*' 'ZELLIJ*' 'CODEX_*' 'CLAUDECODE*' 'ANTIGRAVITY_AGENT*' NO_COLOR
    for pager (PAGER GIT_PAGER GH_PAGER) [[ ${(P)pager-} != cat ]] || unset $pager
    exec "$@"
]=]

-- --- [COMPOSITION] ---------------------------------------------------------------------

local function apply_to_config(config, options)
    -- --- [WORKSPACES]

    local zsh_path = options.paths.zsh
    local function managed_args(...)
        return { zsh_path, "-fc", launch_environment, "zsh", ... }
    end

    local function zellij(...)
        return wezterm.run_child_process({ options.paths.zellij, ... })
    end

    local default_prog = config.default_prog
    local function spawn_command(workspace)
        return {
            args = default_prog or {
                zsh_path,
                "-fc",
                "cd || exit\n" .. launch_environment,
                "zsh",
                options.paths.zellij,
                "attach",
                "--create",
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
        local cwd = pane:get_current_working_dir()
        if not cwd or cwd.scheme ~= "file" then
            return target
        end
        return cwd.file_path .. "/" .. target
    end

    local floats, palette = {}, {}
    for _, command in ipairs(options.commands) do
        local run = wezterm.action_callback(function()
            show_float(command)
        end)
        floats[command.id] = command.float
        table.insert(palette, {
            brief = command.label,
            icon = "md_dock_window",
            action = command.destructive and act.Confirmation({ message = "Run " .. command.label .. "?", action = run }) or run,
        })
    end
    for _, session in ipairs(options.remote_sessions) do
        table.insert(palette, {
            brief = "Zellij on " .. session.name,
            icon = "md_terminal",
            action = wezterm.action_callback(function()
                local _, _, window = wezterm.mux.spawn_window({
                    args = managed_args(table.unpack(session.args)),
                })
                window:set_title(session.name)
            end),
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
            local mux_win = wezterm.mux.get_window(tab.window_id)
            if not mux_win then
                return ""
            end
            return string.format("%s — %d/%d", mux_win:get_workspace(), tab.tab_index + 1, #tabs)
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
