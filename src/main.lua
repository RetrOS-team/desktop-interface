-- desktop-interface -- the shell.
--
-- One full-screen, undecorated, always-on-top surface. Almost all of it is transparent:
-- only the taskbar and whatever menu is open are painted, so the windows underneath show
-- through. That is why the shell can be an ordinary sandboxed package rather than part of
-- the core (plans.md section 3.1) -- it needs pixels and a hit test, not privileged
-- access to the compositor.
--
-- The three pieces are deliberately separate files: `wm` is the window-management policy,
-- `taskbar` and `startmenu` are the furniture. Replacing one of them is how you get a
-- different desktop without rewriting the others.

local ui = require("widgets")
local wm = require("wm")
local taskbar = require("taskbar")
local menu = require("startmenu")

local self_id = 0
local last_area = { w = 0, h = 0, bar = 0 }

function init()
    self_id = retros.window_id()
    retros.set_title("Desktop")
end

--- Tell the core how much of the screen the taskbar has taken, so a maximized window
--- stops above it. Only sent when it changes: the core re-fits every maximized window
--- each time, and doing that 60 times a second would be pure waste.
local function publish_work_area(screen_w, screen_h, bar_h, at_top)
    if last_area.w == screen_w and last_area.h == screen_h
        and last_area.bar == bar_h and last_area.top == at_top then
        return
    end
    last_area.w, last_area.h, last_area.bar, last_area.top = screen_w, screen_h, bar_h, at_top
    local y = at_top and bar_h or 0
    retros.win_set_work_area(0, y, screen_w, screen_h - bar_h)
end

function tick(dt)
    ui.begin_frame()

    local screen_w, screen_h = retros.screen_size()

    -- The shell surface is transparent everywhere it does not draw. Clearing to fully
    -- transparent every frame is what lets the windows below show through, and is also
    -- what erases last frame's menu when it closes.
    retros.clear(retros.rgba(0, 0, 0, 0))

    -- The taskbar decides which edge it is on, so the work area is published after it
    -- has drawn rather than before.
    local consumed, bar_y = taskbar.update(self_id, menu, screen_w, screen_h)
    publish_work_area(screen_w, screen_h, taskbar.height, taskbar.at_top)

    -- The menu is drawn after the taskbar so it overlaps the panel rather than the other
    -- way round, and before the window manager so a click it swallows never also moves a
    -- window. A taskbar at the top grows the menu downwards from its bottom edge.
    local anchor_y = taskbar.at_top and (bar_y + taskbar.height) or bar_y
    if menu.update(0, anchor_y, screen_w, screen_h, taskbar.at_top) then
        consumed = true
    end

    -- Super opens the launcher without the mouse.
    local launcher_key = retros.mem_get_shared("keybind.launcher") or "super"
    if retros.key_pressed(launcher_key) then
        menu.open = not menu.open
    end

    -- The context menu sees the click before the window manager does, so a click that
    -- dismisses a menu cannot also move a window.
    wm.update(self_id, consumed or ui.menu_is_open())

    local action, context = ui.end_frame(screen_w, screen_h)
    if action then
        if context == "taskbar" then
            taskbar.apply_menu(action, self_id)
        else
            wm.apply_menu(action, context)
        end
    end

    -- Published so other packages can react to the desktop's state without asking for
    -- the window-manager permission themselves.
    retros.mem_set_shared("shell.launcher_open", tostring(menu.open))
    retros.mem_set_shared("shell.taskbar_height", tostring(taskbar.height))
    local focused = retros.win_focused()
    if focused ~= 0 then
        retros.mem_set_shared("shell.focused_package", retros.win_package(focused))
    else
        retros.mem_set_shared("shell.focused_package", "")
    end
end

function on_event(name, value)
    if name == "setting" then
        -- Taskbar height is a setting; re-publishing the work area is what makes a
        -- change take effect on already-maximized windows.
        last_area.w = 0
    end
end
