-- startmenu.lua -- the application launcher.
--
-- Structurally a KDE-style menu: a branded sidebar down the left, a column of categories,
-- and a flyout column of the entries in the hovered category -- with a second flyout for
-- sub-categories, so a `Categories=Utility;TextEditor;` entry lands two levels deep
-- instead of in one flat list of everything installed.
--
-- Nothing here knows what packages exist. The whole menu is built from the `.desktop`
-- entries the core collects (see core/src/desktop.rs), which is what lets one package
-- contribute several entries, or none, and lets a user add their own by dropping a file
-- into user/applications/.

local ui = require("widgets")

local menu = {}

local ROW_H = 16
local SIDEBAR_W = 22

-- Columns are sized to their contents rather than to a fixed width. A launcher that
-- ellipsizes the application names is a launcher you cannot read, and the whole point of
-- the menu is reading the names.
local MIN_COL_W = 96
local MAX_COL_W = 220

local function column_width(rows, label_of, extra)
    local widest = 0
    for _, row in ipairs(rows) do
        widest = math.max(widest, ui.text_width(label_of(row)))
    end
    return math.max(MIN_COL_W, math.min(MAX_COL_W, widest + 14 + (extra or 0)))
end

menu.open = false

-- The search field's state. Kept across openings deliberately cleared on open: a menu
-- that reopens still filtered by what you typed last time looks broken.
local search = { text = "", cursor = 0, focused = true }

-- Which category and sub-category the pointer is currently inside. Kept between frames
-- so the flyout does not vanish while the pointer crosses the gap to reach it.
local hovered_category = nil
local hovered_sub = nil

--- Group the flat entry list into `{ name, entries, subs = { {name, entries} } }`.
---
--- Rebuilt only when the entry list actually changes: this runs while a menu is open,
--- which is every frame, and the entry list changes about once a session.
local cache = { signature = nil, categories = nil }

local function build()
    local entries = retros.menu_entries()

    -- A cheap signature: the count plus the first and last id. Menu entries only change
    -- when a package is installed or removed, so this does not need to be a hash.
    local signature = #entries .. "|" .. (entries[1] and entries[1].id or "")
        .. "|" .. (entries[#entries] and entries[#entries].id or "")
    if cache.signature == signature then return cache.categories end

    local order, by_name = {}, {}
    for _, e in ipairs(entries) do
        local name = e.category ~= "" and e.category or "Other"
        local cat = by_name[name]
        if not cat then
            cat = { name = name, entries = {}, subs = {}, sub_order = {} }
            by_name[name] = cat
            order[#order + 1] = cat
        end
        if e.subcategory ~= "" then
            local sub = cat.subs[e.subcategory]
            if not sub then
                sub = { name = e.subcategory, entries = {} }
                cat.subs[e.subcategory] = sub
                cat.sub_order[#cat.sub_order + 1] = sub
            end
            sub.entries[#sub.entries + 1] = e
        else
            cat.entries[#cat.entries + 1] = e
        end
    end

    cache.signature, cache.categories = signature, order
    return order
end

local function panel_height(rows)
    return rows * ROW_H + 6
end

--- The main panel never shrinks below the height its branded sidebar needs. With two
--- categories installed the label would otherwise be cut to "Re", which reads as a bug
--- rather than as a short menu.
local function main_height(rows)
    local label_h = #"RetrOS" * ui.char_h + 12
    return math.max(panel_height(rows), label_h)
end

--- Draw a column of rows and report which one was clicked.
local function column(x, y, w, rows, label_of, on_hover, active_index)
    ui.panel(x, y, w, panel_height(#rows))
    local clicked = nil
    for i, row in ipairs(rows) do
        local ry = y + 3 + (i - 1) * ROW_H
        local over = ui.hovered(x + 3, ry, w - 6, ROW_H)
        if over and on_hover then on_hover(i) end
        if ui.menu_item(x + 3, ry, w - 6, ROW_H, label_of(row), i == active_index) then
            clicked = i
        end
    end
    return clicked
end

--- Draw and run the menu. Returns true when it consumed this frame's click, so the
--- window manager does not also act on it.
---
--- `anchor_x`, `anchor_y` are the bottom-left corner the menu grows up from -- the top of
--- the Start button.
function menu.update(anchor_x, anchor_y, screen_w, screen_h, downwards)
    if not menu.open then
        hovered_category, hovered_sub = nil, nil
        -- Cleared on close rather than on open, so the frame that opens the menu already
        -- shows an empty field.
        search.text, search.cursor, search.focused = "", 0, true
        return false
    end

    -- Escape closes it, as does clicking anywhere that is not the menu.
    if retros.key_pressed("escape") then
        menu.open = false

-- The search field's state. Kept across openings deliberately cleared on open: a menu
-- that reopens still filtered by what you typed last time looks broken.
local search = { text = "", cursor = 0, focused = true }
        return true
    end

    local entries = retros.menu_entries()
    local categories = build()

    -- Typing filters across every category at once and replaces the two-column layout
    -- with a flat result list. A launcher's search is only useful if it ignores the
    -- structure -- knowing which submenu something is in is the thing you did not know.
    local query = search.text:lower()
    local matches = nil
    if query ~= "" then
        matches = {}
        for _, e in ipairs(entries) do
            local haystack = (e.name .. " " .. e.comment .. " " .. e.package .. " "
                .. e.category .. " " .. e.subcategory):lower()
            if haystack:find(query, 1, true) then
                matches[#matches + 1] = e
            end
        end
    end

    if #categories == 0 then
        local w, h = 180, 40
        local x = anchor_x
        local y = downwards and anchor_y or (anchor_y - h)
        ui.panel(x, y, w, h)
        ui.label(x + 8, y + 14, "No applications installed", ui.color.text_muted)
        if ui.mouse.pressed and not ui.hovered(x, y, w, h) then menu.open = false end
        return true
    end

    local category_w = column_width(categories, function(c) return c.name end, 10)
    if matches then
        category_w = math.max(category_w,
            column_width(matches, function(e) return e.name end, 10))
    end
    local main_w = SIDEBAR_W + category_w

    local search_h = ui.char_h + 8
    local rows = matches or categories
    -- Shut Down and Restart live below the categories, separated, exactly where thirty
    -- years of muscle memory expects them.
    local power_h = ROW_H * 2 + 6
    local main_h = main_height(#rows)
    local total_h = main_h + search_h + (matches and 0 or power_h)

    local main_x = anchor_x
    -- Grow away from the panel: up from a bottom taskbar, down from a top one. The
    -- search row sits at the top of the assembly in both cases.
    local top_y = downwards and anchor_y or math.max(0, anchor_y - total_h)
    local main_y = top_y + search_h

    -- The branded sidebar: a vertical strip in the title-bar color, with the system name
    -- running up it. Pure decoration, and the single most recognisable part of the look.
    ui.panel(main_x, main_y, main_w, main_h)
    retros.draw_rect(main_x + 3, main_y + 3, SIDEBAR_W - 3, main_h - 6, ui.color.accent)
    -- Stacked top to bottom, one letter per row. Reading downwards is what people
    -- actually do with a narrow strip; the bottom-up version read as "SOrteR".
    local label = "RetrOS"
    local label_h = #label * ui.char_h
    local cx = main_x + 3 + (SIDEBAR_W - 3 - ui.char_w) // 2
    for i = 1, #label do
        local cy = main_y + (main_h - label_h) // 2 + (i - 1) * ui.char_h
        retros.draw_text(cx, cy, label:sub(i, i), ui.color.selection_text)
    end

    -- The search row spans the whole panel, above the sidebar and the column.
    ui.panel(main_x, top_y, main_w, search_h)
    ui.text_field(main_x + 2, top_y + 2, main_w - 4, search_h - 4, search)
    if search.text == "" and not ui.hovered(main_x, top_y, main_w, search_h) then
        ui.label_v(main_x + 6, top_y + 2, search_h - 4, "Search...", ui.color.text_disabled)
    end

    -- With a filter active the whole two-column dance is replaced by one list.
    if matches then
        if #matches == 0 then
            ui.panel(main_x, main_y, main_w, main_h)
            ui.label_v(main_x + 6, main_y, main_h, "No matches", ui.color.text_muted)
        else
            local clicked = column(main_x, main_y, main_w, matches,
                function(e) return e.name end, nil, nil)
            -- Enter launches the first match, which is what a search box implies.
            if clicked or retros.key_pressed("enter") then
                retros.launch_entry(matches[clicked or 1].id)
                menu.open = false
                search.text, search.cursor = "", 0
                return true
            end
        end
        if ui.mouse.pressed and not ui.hovered(main_x, top_y, main_w, total_h) then
            menu.open = false
        end
        return true
    end

    local hovered_now = nil
    local chosen_category = column(
        main_x + SIDEBAR_W, main_y, category_w, categories,
        function(c) return c.name end,
        function(i) hovered_now = i end,
        hovered_category)
    if hovered_now then hovered_category = hovered_now end
    if chosen_category then hovered_category = chosen_category end

    -- The category column's rows carry an arrow, because they open a flyout rather than
    -- launching anything.
    for i = 1, #categories do
        local ry = main_y + 3 + (i - 1) * ROW_H
        local over = i == hovered_category
        ui.arrow(main_x + SIDEBAR_W + category_w - 9, ry + ROW_H // 2, "right",
            over and ui.color.selection_text or ui.color.text)
    end

    local launched = nil
    local cat = hovered_category and categories[hovered_category]
    if cat then
        -- Sub-categories first, then loose entries, so the structure reads top-down.
        local rows = {}
        for _, sub in ipairs(cat.sub_order) do
            rows[#rows + 1] = { kind = "sub", sub = sub, label = sub.name }
        end
        for _, e in ipairs(cat.entries) do
            rows[#rows + 1] = { kind = "entry", entry = e, label = e.name }
        end

        local entry_w = column_width(rows, function(r) return r.label end, 10)
        local flyout_h = panel_height(#rows)
        local flyout_x = main_x + main_w
        local flyout_y = math.min(
            math.max(0, main_y + 3 + (hovered_category - 1) * ROW_H - 3),
            math.max(0, screen_h - flyout_h))
        -- Flip to the left of the menu when there is no room on the right.
        if flyout_x + entry_w > screen_w then flyout_x = main_x - entry_w end

        local sub_hover = nil
        local clicked = column(flyout_x, flyout_y, entry_w, rows,
            function(r) return r.label end,
            function(i) sub_hover = i end,
            nil)

        for i, row in ipairs(rows) do
            if row.kind == "sub" then
                local ry = flyout_y + 3 + (i - 1) * ROW_H
                ui.arrow(flyout_x + entry_w - 9, ry + ROW_H // 2, "right", ui.color.text)
            end
        end

        if sub_hover and rows[sub_hover] and rows[sub_hover].kind == "sub" then
            hovered_sub = { index = sub_hover, sub = rows[sub_hover].sub,
                            x = flyout_x + entry_w, y = flyout_y + 3 + (sub_hover - 1) * ROW_H - 3 }
        elseif sub_hover then
            hovered_sub = nil
        end

        if clicked and rows[clicked].kind == "entry" then
            launched = rows[clicked].entry.id
        end

        -- The second-level flyout.
        if hovered_sub then
            local sub_rows = hovered_sub.sub.entries
            local sub_w = column_width(sub_rows, function(e) return e.name end)
            local sub_h = panel_height(#sub_rows)
            local sx = hovered_sub.x
            if sx + sub_w > screen_w then sx = flyout_x - sub_w end
            local sy = math.min(hovered_sub.y, math.max(0, screen_h - sub_h))
            local sub_clicked = column(sx, sy, sub_w, sub_rows,
                function(e) return e.name end, nil, nil)
            if sub_clicked then launched = sub_rows[sub_clicked].id end
        end
    end

    -- The power block. Drawn only in the unfiltered view: a search for "cal" should not
    -- put "Shut Down" one keystroke from Enter.
    if not matches then
        local py = main_y + main_h
        ui.panel(main_x, py, main_w, power_h)
        if ui.menu_item(main_x + 3, py + 3, main_w - 6, ROW_H, "Restart") then
            menu.open = false
            retros.reboot()
            return true
        end
        if ui.menu_item(main_x + 3, py + 3 + ROW_H, main_w - 6, ROW_H, "Shut Down") then
            menu.open = false
            retros.shutdown()
            return true
        end
    end

    if launched then
        retros.launch_entry(launched)
        menu.open = false

-- The search field's state. Kept across openings deliberately cleared on open: a menu
-- that reopens still filtered by what you typed last time looks broken.
local search = { text = "", cursor = 0, focused = true }
        hovered_sub = nil
        return true
    end

    -- Any press outside the whole assembly dismisses. The caller has already handled a
    -- press on the Start button itself, so this cannot immediately re-close it.
    if ui.mouse.pressed and not ui.hovered(main_x, top_y, main_w, total_h) then
        local inside_flyout = false
        if cat then
            inside_flyout = ui.hovered(main_x + main_w, 0, MAX_COL_W * 2, screen_h)
        end
        if not inside_flyout then menu.open = false end
    end

    return true
end

return menu
