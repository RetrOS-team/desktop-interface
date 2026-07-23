-- wm.lua -- window management policy.
--
-- The core owns the *mechanism*: where windows are, what the chrome looks like, which
-- pixel of it a point lands on. Everything in this file is *policy*: that dragging a
-- title bar moves a window, that dragging an edge resizes it, that double-clicking a
-- title bar maximizes it. Swapping this file out is how you get a different window
-- manager without touching the engine (plans.md section 3.1).
--
-- The whole file runs off `retros.win_hit_test`, which answers "which window, and which
-- part of it". Re-deriving that here from win_rect would mean duplicating the theme's
-- geometry, and the two would drift the first time a theme changed the border width.

local ui = require("widgets")

local wm = {}

-- What the pointer is currently doing. Exactly one gesture is active at a time, which is
-- what stops a drag that starts on a title bar from also resizing something.
local drag = nil

-- The button a press landed on. A button only fires if the release lands on the *same*
-- button, so sliding off one cancels it -- the behaviour every real toolkit has.
local armed = nil

-- For the double-click that maximizes: which window, and how long ago.
local last_click = { window = 0, frame = -1000 }
local DOUBLE_CLICK_FRAMES = 24

-- Cursor names, keyed by the zone the core reported. The names match the shapes in
-- ui/cursors/default.pointer.
local ZONE_CURSOR = {
    ["resize-n"] = "resize-n",
    ["resize-s"] = "resize-s",
    ["resize-e"] = "resize-e",
    ["resize-w"] = "resize-w",
    ["resize-ne"] = "resize-ne",
    ["resize-nw"] = "resize-nw",
    ["resize-se"] = "resize-se",
    ["resize-sw"] = "resize-sw",
    ["title"] = "default",
}

local MIN_W, MIN_H = 96, 48

--- Every window the shell should manage: not its own surface, and not anything pinned
--- to a layer (a wallpaper below, a panel above), since those are furniture rather than
--- windows the user moves around.
function wm.managed(self_id)
    local out = {}
    for _, w in ipairs(retros.win_list()) do
        if w.id ~= self_id and not w.always_on_top and not w.always_on_bottom then
            out[#out + 1] = w
        end
    end
    return out
end

local function begin_resize(id, zone, mx, my)
    local target
    for _, w in ipairs(retros.win_list()) do
        if w.id == id then target = w end
    end
    if not target then return end

    drag = {
        kind = "resize",
        id = id,
        zone = zone,
        -- The edges being dragged, decoded once from the zone name.
        left = zone:find("w") ~= nil,
        right = zone:find("e") ~= nil,
        top = zone:find("n") ~= nil,
        bottom = zone:find("s") ~= nil,
        -- The anchor is the window as it was when the drag started; deriving each frame
        -- from the previous frame accumulates rounding and the window creeps.
        x0 = target.x, y0 = target.y, w0 = target.w, h0 = target.h,
        mx0 = mx, my0 = my,
    }
end

local function update_resize(mx, my)
    local d = drag
    local x, y, w, h = d.x0, d.y0, d.w0, d.h0
    local dx, dy = mx - d.mx0, my - d.my0

    if d.right then w = d.w0 + dx end
    if d.bottom then h = d.h0 + dy end
    if d.left then
        -- Dragging the left edge moves the origin and changes the size together, and the
        -- clamp has to apply to both at once, or the window walks left once it has hit
        -- its minimum width.
        if d.w0 - dx < MIN_W then dx = d.w0 - MIN_W end
        x, w = d.x0 + dx, d.w0 - dx
    end
    if d.top then
        if d.h0 - dy < MIN_H then dy = d.h0 - MIN_H end
        y, h = d.y0 + dy, d.h0 - dy
    end

    w = math.max(MIN_W, w)
    h = math.max(MIN_H, h)
    retros.win_move(d.id, x, y)
    retros.win_resize(d.id, w, h)
end

--- Run one frame of window management.
---
--- `blocked` is true when something else (the start menu, a taskbar button) already
--- claimed this click, so the same press does not both dismiss a menu and start a drag.
function wm.update(self_id, blocked)
    local mx, my = retros.mouse_pos()
    local down = retros.mouse_button_down("left")
    local pressed = retros.mouse_button_pressed("left")
    local released = retros.mouse_button_released("left")
    local frame = retros.frame_count()

    -- A gesture in progress owns the pointer until the button comes up, wherever it
    -- has wandered to.
    if drag and down then
        if drag.kind == "move" then
            retros.win_move(drag.id, mx - drag.dx, my - drag.dy)
            retros.set_cursor("grabbing")
        else
            update_resize(mx, my)
            retros.set_cursor(ZONE_CURSOR[drag.zone] or "default")
        end
        return true
    end
    if drag and not down then
        drag = nil
    end

    local id, zone = retros.win_hit_test(mx, my)
    if id == 0 then
        armed = nil
        return false
    end

    -- Hovering a resize edge shows the matching cursor even before anything is pressed,
    -- which is the only cue that the edge is grabbable at all.
    if not blocked and ZONE_CURSOR[zone] and zone ~= "title" then
        retros.set_cursor(ZONE_CURSOR[zone])
    end

    -- A right press focuses the window under it, exactly like a left press. Without this
    -- the first right-click on an unfocused window did nothing at all -- the app cannot
    -- read input until it is focused, so the click that would have focused it was the one
    -- click it could not see. That is the "context menus sometimes do not open" symptom.
    if ui.mouse.right_pressed and not blocked and zone ~= "title" then
        retros.win_raise(id)
        retros.win_focus(id)
        -- Not consumed: the app itself still gets to act on this press, because the core
        -- ticks apps in launch order and the shell is first.
    end

    -- Right-clicking a title bar opens the window menu, exactly where the alt-space menu
    -- used to live. Built from the window's own capabilities so a fixed-size window is
    -- not offered a Maximize it would refuse.
    if ui.mouse.right_pressed and not blocked and zone == "title" then
        local target
        for _, w in ipairs(retros.win_list()) do
            if w.id == id then target = w end
        end
        if target then
            local state = retros.win_state(id)
            ui.open_menu(mx, my, {
                { label = "Restore", id = "normal", enabled = state ~= "normal" },
                { label = "Minimize", id = "minimized", enabled = target.minimizable },
                { label = "Maximize", id = "maximized",
                  enabled = target.maximizable and state ~= "maximized" },
                "-",
                { label = "Close", id = "close" },
            }, id)
        end
        return true
    end

    if pressed and not blocked then
        -- Any press on a window raises and focuses it, before deciding what the press
        -- also means. Click-to-focus is the policy; the core has no opinion.
        retros.win_raise(id)
        retros.win_focus(id)

        if zone == "title" then
            local double = id == last_click.window and (frame - last_click.frame) < DOUBLE_CLICK_FRAMES
            last_click.window, last_click.frame = id, frame
            if double then
                -- Double-clicking the title bar toggles maximize, as it has since 1995.
                local state = retros.win_state(id)
                retros.win_set_state(id, state == "maximized" and "normal" or "maximized")
            else
                -- A maximized window is not draggable: there is nowhere to drag it to.
                if retros.win_state(id) ~= "maximized" then
                    local target
                    for _, w in ipairs(retros.win_list()) do
                        if w.id == id then target = w end
                    end
                    if target then
                        drag = { kind = "move", id = id, dx = mx - target.x, dy = my - target.y }
                    end
                end
            end
        elseif zone == "close" or zone == "minimize" or zone == "maximize" then
            armed = { id = id, zone = zone }
        elseif ZONE_CURSOR[zone] then
            begin_resize(id, zone, mx, my)
        end
        return true
    end

    if released and armed then
        -- Only fire when the release is still over the button that was pressed.
        if armed.id == id and armed.zone == zone then
            if zone == "close" then
                retros.win_close(id)
            elseif zone == "minimize" then
                retros.win_set_state(id, "minimized")
            elseif zone == "maximize" then
                local state = retros.win_state(id)
                retros.win_set_state(id, state == "maximized" and "normal" or "maximized")
            end
        end
        armed = nil
        return true
    end

    return false
end

--- Carry out whatever the window menu chose. Called by the shell after `ui.context_menu`
--- so the menu is drawn on top of everything, including the window it belongs to.
function wm.apply_menu(action, window)
    if not window or window == 0 then return end
    if action == "close" then
        retros.win_close(window)
    elseif action == "normal" or action == "minimized" or action == "maximized" then
        retros.win_set_state(window, action)
        if action ~= "minimized" then
            wm.activate(window)
        end
    end
end

--- Bring a window back and focus it, whatever state it was in. Used by taskbar buttons.
function wm.activate(id)
    if retros.win_state(id) == "minimized" then
        retros.win_set_state(id, "normal")
    end
    retros.win_raise(id)
    retros.win_focus(id)
end

--- Clicking the taskbar button of the window you are already using minimizes it, which
--- is what makes the taskbar a toggle rather than a one-way switch.
function wm.toggle(id)
    if retros.win_focused() == id and retros.win_state(id) ~= "minimized" then
        retros.win_set_state(id, "minimized")
    else
        wm.activate(id)
    end
end

return wm
