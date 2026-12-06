local wezterm = require("wezterm")
local act = wezterm.action
local rows = require("rows")

-- --- [OPERATIONS] ----------------------------------------------------------------------

local function workspace_row(name)
    for _, w in ipairs(rows.workspaces) do
        if w.name == name then
            return w
        end
    end
end

local function session_args(name)
    local w = workspace_row(name)
    local launch = [[unset -m 'WEZTERM_*' 'TERM_PROGRAM*' '__HM_*' 'ZELLIJ*'; cd -- "$1" && shift && exec "$@"]]
    return {
        rows.paths.zsh,
        "-lc",
        launch,
        "zsh",
        w and w.cwd or wezterm.home_dir,
        rows.paths.zellij_attach,
        name,
    }
end

local function float_key(cmd)
    if cmd.scope == "workspace" then
        return cmd.id .. "@" .. wezterm.mux.get_active_workspace()
    end
    return cmd.id
end

local function focus_float(cmd)
    local window_id = (wezterm.GLOBAL.deck_floats or {})[float_key(cmd)]
    local ok, mux_window = pcall(wezterm.mux.get_window, window_id)
    if not ok then
        return false
    end
    mux_window:set_workspace(wezterm.mux.get_active_workspace())
    mux_window:gui_window():focus()
    return true
end

local function spawn_float(cmd)
    if focus_float(cmd) then
        return
    end
    local wrow = cmd.scope == "workspace" and workspace_row(wezterm.mux.get_active_workspace()) or nil
    local float = rows.floats[cmd.float]
    local ok, spawned, pane, window = pcall(wezterm.mux.spawn_window, {
        args = cmd.args,
        cwd = wrow and wrow.cwd,
        width = float.width,
        height = float.height,
    })
    if not ok then
        wezterm.log_error("deck: float spawn failed: " .. tostring(spawned))
        return
    end
    local gui = window:gui_window()
    gui:set_config_overrides({
        window_background_opacity = float.opacity,
    })
    gui:perform_action(act.SetWindowLevel(float.level), pane)
    local registry = wezterm.GLOBAL.deck_floats or {}
    registry[float_key(cmd)] = window:window_id()
    wezterm.GLOBAL.deck_floats = registry
end

local function command_action(cmd)
    local action = wezterm.action_callback(function()
        spawn_float(cmd)
    end)
    if cmd.destructive then
        return act.Confirmation({ message = "Run destructive deck command: " .. cmd.label .. "?", action = action })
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
        wezterm.log_error("deck: focused pane reported no working directory")
        return nil
    end
    return cwd.file_path .. "/" .. target
end

local select_kinds = {
    ["edit"] = function(_, pane, sel)
        local file, position = sel:match("^([^:]+)(:%d.*)$")
        local path = file and resolve(pane, file)
        if path then
            wezterm.background_child_process({ rows.paths.code, "--goto", path .. position })
        end
    end,
    ["open"] = function(_, pane, sel)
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
        kind(window, pane, window:get_selection_text_for_pane(pane))
    end)
end

local function workspace_choices()
    local choices, seen = {}, {}
    for _, w in ipairs(rows.workspaces) do
        choices[#choices + 1] = { id = w.name, label = w.label .. "  " .. w.name }
        seen[w.name] = true
    end
    for _, name in ipairs(wezterm.mux.get_workspace_names()) do
        if not seen[name] then
            choices[#choices + 1] = { id = name, label = "[LIVE]  " .. name }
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

local function key_actions(launcher, quick_select)
    local prompt = {
        description = "New workspace name:",
        prompt = "workspace ❯ ",
        action = wezterm.action_callback(function(win, p, line)
            if line and line ~= "" then
                switch_workspace(win, p, line)
            end
        end),
    }
    return {
        ["copy"] = act.CopyTo("Clipboard"),
        ["paste"] = act.PasteFrom("Clipboard"),
        ["spawn-window"] = wezterm.action_callback(function(window, _)
            local ws = window:active_workspace()
            wezterm.mux.spawn_window({ workspace = ws, cwd = wezterm.home_dir, args = session_args(ws) })
        end),
        ["quit"] = act.QuitApplication,
        ["hide-app"] = act.HideApplication,
        ["minimize"] = act.Hide,
        ["font-inc"] = act.IncreaseFontSize,
        ["font-dec"] = act.DecreaseFontSize,
        ["font-reset"] = act.ResetFontSize,
        ["reload"] = act.ReloadConfiguration,
        ["palette"] = act.ActivateCommandPalette,
        ["char-select"] = act.CharSelect,
        ["debug-overlay"] = act.ShowDebugOverlay,
        ["quick-select"] = quick_select,
        ["launcher"] = act.ShowLauncherArgs(launcher),
        ["workspace-switch"] = wezterm.action_callback(function(window, pane)
            window:perform_action(
                act.InputSelector({
                    title = "deck workspaces",
                    fuzzy = true,
                    choices = workspace_choices(),
                    action = pick_workspace,
                }),
                pane
            )
        end),
        ["workspace-new"] = act.PromptInputLine(prompt),
    }
end

local function font_chain(weight, style)
    local list = {}
    for i, family in ipairs(rows.font.chain) do
        list[i] = { family = family, weight = weight, style = style }
    end
    return wezterm.font_with_fallback(list)
end

-- --- [COMPOSITION] ---------------------------------------------------------------------

local M = { palette = {} }

function M.apply(config)
    config.font = wezterm.font_with_fallback(rows.font.chain)
    config.font_rules = {
        { intensity = "Bold", italic = false, font = font_chain("Bold", "Normal") },
        { intensity = "Bold", italic = true, font = font_chain("Bold", "Italic") },
        { intensity = "Half", italic = false, font = font_chain("Light", "Normal") },
        { intensity = "Half", italic = true, font = font_chain("Light", "Italic") },
    }
    config.font_size = rows.font.size
    config.line_height = rows.font.line_height
    config.window_frame = { font = config.font }

    config.mouse_bindings = {
        { event = { Down = { streak = 1, button = "Left" } }, mods = "SUPER", mouse_reporting = true, action = act.Nop },
        { event = { Up = { streak = 1, button = "Left" } }, mods = "SUPER", mouse_reporting = true, action = act.OpenLinkAtMouseCursor },
    }

    config.default_prog = session_args(config.default_workspace)

    M.palette = {}
    for _, cmd in ipairs(rows.commands) do
        M.palette[#M.palette + 1] = { brief = cmd.label, icon = rows.palette_icons.command, action = command_action(cmd) }
    end
    for _, pattern in ipairs(rows.quick_select) do
        local action = select_action(pattern)
        M.palette[#M.palette + 1] = {
            brief = "quick select: " .. pattern.id,
            icon = rows.palette_icons.quick_select,
            action = act.QuickSelectArgs({
                label = pattern.id,
                patterns = { pattern.regex },
                action = action,
                skip_action_on_paste = action and true or nil,
            }),
        }
    end

    local quick_select = act.QuickSelect
    local launcher = {
        flags = "FUZZY|COMMANDS|KEY_ASSIGNMENTS|WORKSPACES",
        title = "deck launcher",
        help_text = "Enter=run  Esc=cancel  /=filter",
        fuzzy_help_text = "Launcher: ",
    }

    local actions = key_actions(launcher, quick_select)
    config.keys = {}
    for _, row in ipairs(rows.keys) do
        local action = actions[row.action]
        if action == nil then
            wezterm.log_error("deck: chord action without dispatch arm: " .. row.action)
        else
            table.insert(config.keys, { key = row.key, mods = row.mods, action = action })
        end
    end
end

-- --- [EXPORTS] -------------------------------------------------------------------------

return M
