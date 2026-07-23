-- taskbar.lua -- the panel along the bottom of the screen.
--
-- Start button, one button per managed window, and a sunken tray holding the clock.
-- Everything is drawn with the shared widget toolkit, so it picks up the same bevels and
-- grays as every package's own UI rather than inventing a second look.

local ui = require("widgets")
local wm = require("wm")

local taskbar = {}

taskbar.height = 28
local START_W = 54
local TRAY_MARGIN = 4
local MAX_BUTTON_W = 140
local MIN_BUTTON_W = 40

--- The Windows-style four-pane logo, drawn from rectangles because a 16x16 sprite would
--- be an asset to ship, load and fail to find.
local function draw_logo(x, y)
    local size = 5
    local gap = 1
    local colors = {
        retros.rgb(0xE0, 0x30, 0x30),
        retros.rgb(0x30, 0xA0, 0x40),
        retros.rgb(0x30, 0x60, 0xC0),
        retros.rgb(0xE0, 0xB0, 0x20),
    }
    local i = 1
    for row = 0, 1 do
        for col = 0, 1 do
            retros.draw_rect(x + col * (size + gap), y + row * (size + gap), size, size, colors[i])
            i = i + 1
        end
    end
end

--- The clock, in whichever format the user asked for.
---
--- Seconds are deliberately not shown: they tick too fast to read and make the panel
--- look busy for no information.
local function clock_text(format)
    if format == "hidden" then return nil end
    local iso = retros.now_iso8601()          -- "1995-08-24T13:22:07Z"
    local hh = tonumber(iso:sub(12, 13))
    local mm = iso:sub(15, 16)
    if not hh or mm == "" then return "--:--" end
    if format == "12-hour" then
        local suffix = hh < 12 and "AM" or "PM"
        local h12 = hh % 12
        if h12 == 0 then h12 = 12 end
        return string.format("%d:%s %s", h12, mm, suffix)
    end
    return string.format("%02d:%s", hh, mm)
end

--- Draw the panel and handle its clicks.
---
--- Returns true when the click was consumed here, and the y coordinate of the panel top
--- so the caller can anchor the start menu to it.
function taskbar.update(self_id, menu, screen_w, screen_h)
    local h = taskbar.height
    -- Settings are read every frame rather than cached: they are two string lookups, and
    -- caching them would mean a second code path to invalidate when one changes.
    taskbar.at_top = retros.setting("taskbar_position") == "top"
    local y = taskbar.at_top and 0 or (screen_h - h)
    local consumed = false

    ui.panel(0, y, screen_w, h)

    -- Start button. It stays visually pressed while the menu is open, which is the only
    -- indication that the menu belongs to it.
    if ui.button(2, y + 2, START_W, h - 4, "", { held = menu.open }) then
        menu.open = not menu.open
        consumed = true
    end
    draw_logo(2 + 5, y + 2 + (h - 4 - 11) // 2)
    ui.label_v(2 + 20, y + 2, h - 4, "Start")

    -- The tray: a sunken well at the right holding the clock. With the clock hidden the
    -- well goes too -- an empty sunken box reads as a missing feature.
    local time = clock_text(retros.setting("clock_format"))
    local tray_x = screen_w - TRAY_MARGIN
    if time then
        local tray_w = ui.text_width(time) + 12
        tray_x = screen_w - tray_w - TRAY_MARGIN
        ui.panel(tray_x, y + 3, tray_w, h - 6, true)
        ui.label_v(tray_x + 6, y + 3, h - 6, time)
    end

    -- One button per window, sharing whatever room is left.
    local windows = wm.managed(self_id)
    local first_x = START_W + 8
    local room = tray_x - first_x - 6
    if #windows > 0 and room > MIN_BUTTON_W then
        local button_w = math.min(MAX_BUTTON_W, room // #windows - 2)
        if button_w >= MIN_BUTTON_W then
            local focused = retros.win_focused()
            for i, w in ipairs(windows) do
                local bx = first_x + (i - 1) * (button_w + 2)
                local title = retros.win_title(w.id)
                -- A minimized window's button is drawn raised even when it is focused:
                -- "focused but not on screen" would otherwise look identical to
                -- "focused and in front of you".
                local active = w.id == focused and w.state ~= "minimized"
                if ui.button(bx, y + 3, button_w, h - 6, title, { held = active }) then
                    wm.toggle(w.id)
                    consumed = true
                end
            end
        end
    end

    -- Right-clicking the panel offers the desktop-wide actions. Minimizing everything
    -- used to happen on the right-click itself, which was undiscoverable and impossible
    -- to undo; it is now one entry in a menu that also offers the reverse.
    if ui.mouse.right_pressed and ui.hovered(0, y, screen_w, h) then
        ui.open_menu(ui.mouse.x, ui.mouse.y, {
            { label = "Cascade windows", id = "cascade", enabled = #windows > 0 },
            { label = "Minimize all", id = "minimize-all", enabled = #windows > 0 },
            { label = "Restore all", id = "restore-all", enabled = #windows > 0 },
            "-",
            { label = "Task Manager", id = "task-manager" },
            { label = "Settings", id = "settings" },
        }, "taskbar")
        consumed = true
    end

    -- A press anywhere on the panel counts as consumed, so it never falls through to the
    -- window underneath -- there is no window underneath, but the menu should still close.
    if ui.mouse.pressed and ui.hovered(0, y, screen_w, h) then
        consumed = true
    end

    return consumed, y
end

--- Carry out a taskbar menu choice.
function taskbar.apply_menu(action, self_id)
    local windows = wm.managed(self_id)
    if action == "minimize-all" then
        for _, w in ipairs(windows) do
            retros.win_set_state(w.id, "minimized")
        end
    elseif action == "restore-all" then
        for _, w in ipairs(windows) do
            if w.state == "minimized" then retros.win_set_state(w.id, "normal") end
        end
    elseif action == "cascade" then
        -- Step by the title bar height so every window keeps a grabbable strip visible,
        -- which is the entire point of cascading rather than stacking.
        local step = ui.title_bar_height + ui.border_width
        local x, y = 8, 8
        for _, w in ipairs(windows) do
            if w.state ~= "minimized" then
                if w.state == "maximized" then retros.win_set_state(w.id, "normal") end
                retros.win_move(w.id, x + ui.border_width, y + step)
                retros.win_raise(w.id)
                x, y = x + step, y + step
            end
        end
    elseif action == "task-manager" or action == "settings" then
        retros.launch_package(action, "")
    end
end

return taskbar
