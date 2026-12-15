-- KOReader settings for band music, copied by the Kobo setup page only to a device that
-- hasn't got its own settings.reader.lua. Everything else stays at KOReader's defaults.
-- (On a device that has one, the page can set just the two touch settings instead.)
return {
    -- Long-press on the music does nothing (no dictionary or highlight menu).
    ["default_highlight_action"] = "nothing",
    -- No double taps: a single tap turns the page straight away.
    ["disable_double_tap"] = true,
    -- Sleep screen: no cover picture, just a message with the battery level.
    ["screensaver_delay"] = "disable",
    ["screensaver_hide_fallback_msg"] = false,
    ["screensaver_img_background"] = "black",
    ["screensaver_message"] = "sleeping - %b % %B",
    ["screensaver_message_position"] = "bottom",
    ["screensaver_msg_background"] = "none",
    ["screensaver_rotate_auto_for_best_fit"] = false,
    ["screensaver_show_message"] = true,
    ["screensaver_stretch_images"] = false,
    ["screensaver_type"] = "disable",
}
