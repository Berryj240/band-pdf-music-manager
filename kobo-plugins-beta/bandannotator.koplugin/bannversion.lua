--[[--
Is this KOReader new enough for Band PDF Annotator? (1.4.2)

Pure logic (no KOReader needed), so it can be tested on its own. main.lua
gathers the facts about the device and shows the message.

  * "annotations": KOReader older than 2024.11 has no ffi.loadlib, so the Annotator
    can't read the piece map inside a band setlist. Annotations then don't sync, and
    every band setlist looks "built before annotations could sync". Must update.
  * "pen": a Kobo with a pen (Sage, Elipsa, Elipsa 2E, Libra Colour) on a
    KOReader without the pen API (2026.07+): the pen just acts as a finger.
    Worth updating, but annotations work.

The message is shown at the first start after each Annotator update, and the
"annotations" one again once a week while the device still needs updating.
]]

local M = {}

M.ANNOTATIONS_MIN = "2024.11"
M.PEN_MIN = "2026.07"
M.REPEAT_SECONDS = 7 * 24 * 3600
M.HELP = "Ask whoever looks after the band's Kobos if you'd like a hand."

--- What's wrong with this KOReader, if anything?
-- facts = {has_loadlib, kobo_pen, has_stylus}
-- @treturn string|nil "annotations", "pen" or nil
function M.problem(facts)
    if not facts.has_loadlib then return "annotations" end
    if facts.kobo_pen and not facts.has_stylus then return "pen" end
    return nil
end

--- Should the message be shown now?
-- note = what was saved last time it was shown ({for_version, problem, at}) or nil.
function M.shouldShow(problem, note, plugin_version, now)
    if not problem then return false end
    if type(note) ~= "table" then return true end
    if note.for_version ~= plugin_version or note.problem ~= problem then return true end
    if problem == "annotations" and (now - (tonumber(note.at) or 0)) >= M.REPEAT_SECONDS then return true end
    return false
end

--- The message text. version_text = this KOReader's version ("2024.08"), or nil.
-- band = this device has the band setup (1.5.0); otherwise nothing about the band
-- or who to ask, as people outside the band use the Annotator too.
function M.text(problem, version_text, band)
    local has = version_text and ("This device has KOReader " .. version_text .. ". ") or ""
    local how = "To update: tap the top of the screen, open the ☰ menu, then Update → Check for updates (Wi-Fi needed)."
    if not band then
        if problem == "annotations" then
            return "Band PDF Annotator needs a newer KOReader.\n\n" .. has ..
                "It's made for KOReader " .. M.ANNOTATIONS_MIN .. " or newer, so please update.\n\n" .. how
        elseif problem == "pen" then
            return "Update KOReader to use your pen.\n\n" .. has ..
                "Band PDF Annotator can use this device's pen (with its eraser and palm rejection) from KOReader " ..
                M.PEN_MIN .. " or newer. Until then the pen works like a finger; your annotations are fine.\n\n" .. how
        end
        return nil
    end
    if problem == "annotations" then
        return "Band PDF Annotator needs a newer KOReader.\n\n" .. has ..
            "Your annotations need KOReader " .. M.ANNOTATIONS_MIN .. " or newer: until it's updated, annotations won't sync " ..
            "with the band website and band setlists can't be annotated.\n\n" .. how .. "\n\n" .. M.HELP
    elseif problem == "pen" then
        return "Update KOReader to use your pen.\n\n" .. has ..
            "Band PDF Annotator can use this Kobo's pen (with its eraser and palm rejection) from KOReader " ..
            M.PEN_MIN .. " or newer. Until then the pen works like a finger; your annotations are fine.\n\n" ..
            how .. "\n\n" .. M.HELP
    end
    return nil
end

return M
