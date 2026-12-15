-- KOReader gestures for band music (copied by the Kobo setup page only to a device that
-- hasn't got its own gestures.lua, unless "Replace" is ticked; the old one is backed up).
-- KOReader uses this file whole: a gesture that isn't listed does nothing.
-- Kept short on purpose (John, 11 Nov 2026), so there's little to remember.
--
-- Reading music:
--   swipe left along the top edge   lock / unlock the screen (rain, bumps)
--   swipe up / down the left edge   brightness
--   swipe up / down the right edge  warmth
--   tap bottom-left corner          light on / off
--   tap top-left corner             table of contents (the setlist's pieces)
--   tap top-right corner            previous document
--   tap bottom-right corner         Band PDF Annotator's draw mode (its Done button, bottom
--                                   right of its toolbar, closes it; nothing else works while
--                                   drawing)
--   short diagonal swipe            full screen refresh
-- File browser:
--   the same light swipes and bottom-left tap, the + menu on a top-right tap, and the
--   short diagonal swipe for a full refresh.
-- Everything else (swipe patterns, two-finger swipes, pinch, spread, other corners) does nothing.
return {
    ["custom_multiswipes"] = {},
    ["gesture_fm"] = {
        ["multiswipe"] = {},
        ["multiswipe_east_north"] = {},
        ["multiswipe_east_north_west"] = {},
        ["multiswipe_east_north_west_east"] = {},
        ["multiswipe_east_south"] = {},
        ["multiswipe_east_south_west"] = {},
        ["multiswipe_east_south_west_north"] = {},
        ["multiswipe_east_west"] = {},
        ["multiswipe_east_west_east"] = {},
        ["multiswipe_north_east"] = {},
        ["multiswipe_north_east_south"] = {},
        ["multiswipe_north_south"] = {},
        ["multiswipe_north_south_north"] = {},
        ["multiswipe_north_west"] = {},
        ["multiswipe_north_west_south"] = {},
        ["multiswipe_northeast_southeast"] = {},
        ["multiswipe_northwest_southwest_northwest"] = {},
        ["multiswipe_south_east"] = {},
        ["multiswipe_south_east_north"] = {},
        ["multiswipe_south_east_north_south"] = {},
        ["multiswipe_south_east_north_west"] = {},
        ["multiswipe_south_north"] = {},
        ["multiswipe_south_north_south"] = {},
        ["multiswipe_south_west"] = {},
        ["multiswipe_south_west_north"] = {},
        ["multiswipe_south_west_north_east"] = {},
        ["multiswipe_southeast_northeast"] = {},
        ["multiswipe_southeast_northeast_northwest"] = {},
        ["multiswipe_southeast_southwest_northwest"] = {},
        ["multiswipe_west_east"] = {},
        ["multiswipe_west_east_west"] = {},
        ["multiswipe_west_north"] = {},
        ["multiswipe_west_north_east"] = {},
        ["multiswipe_west_south"] = {},
        ["multiswipe_west_south_east"] = {},
        ["multiswipe_west_south_east_north"] = {},
        ["one_finger_swipe_left_edge_down"] = {
            ["decrease_frontlight"] = 0,
        },
        ["one_finger_swipe_left_edge_up"] = {
            ["increase_frontlight"] = 0,
        },
        ["one_finger_swipe_right_edge_down"] = {
            ["decrease_frontlight_warmth"] = 0,
        },
        ["one_finger_swipe_right_edge_up"] = {
            ["increase_frontlight_warmth"] = 0,
        },
        ["short_diagonal_swipe"] = {
            ["full_refresh"] = true,
        },
        ["tap_left_bottom_corner"] = {
            ["toggle_frontlight"] = true,
        },
        ["tap_right_bottom_corner"] = {},
        ["tap_top_left_corner"] = {},
        ["tap_top_right_corner"] = {
            ["show_plus_menu"] = true,
        },
        ["two_finger_swipe_east"] = {},
        ["two_finger_swipe_north"] = {},
        ["two_finger_swipe_northeast"] = {},
        ["two_finger_swipe_northwest"] = {},
        ["two_finger_swipe_south"] = {},
        ["two_finger_swipe_southeast"] = {},
        ["two_finger_swipe_southwest"] = {},
        ["two_finger_swipe_west"] = {},
    },
    ["gesture_reader"] = {
        ["multiswipe"] = {},
        ["multiswipe_east_north"] = {},
        ["multiswipe_east_north_west"] = {},
        ["multiswipe_east_north_west_east"] = {},
        ["multiswipe_east_south"] = {},
        ["multiswipe_east_south_west"] = {},
        ["multiswipe_east_south_west_north"] = {},
        ["multiswipe_east_west"] = {},
        ["multiswipe_east_west_east"] = {},
        ["multiswipe_north_east"] = {},
        ["multiswipe_north_east_south"] = {},
        ["multiswipe_north_south"] = {},
        ["multiswipe_north_south_north"] = {},
        ["multiswipe_north_west"] = {},
        ["multiswipe_north_west_south"] = {},
        ["multiswipe_northeast_southeast"] = {},
        ["multiswipe_northwest_southwest_northwest"] = {},
        ["multiswipe_south_east"] = {},
        ["multiswipe_south_east_north"] = {},
        ["multiswipe_south_east_north_south"] = {},
        ["multiswipe_south_east_north_west"] = {},
        ["multiswipe_south_north"] = {},
        ["multiswipe_south_north_south"] = {},
        ["multiswipe_south_west"] = {},
        ["multiswipe_south_west_north"] = {},
        ["multiswipe_south_west_north_east"] = {},
        ["multiswipe_southeast_northeast"] = {},
        ["multiswipe_southeast_northeast_northwest"] = {},
        ["multiswipe_southeast_southwest_northwest"] = {},
        ["multiswipe_west_east"] = {},
        ["multiswipe_west_east_west"] = {},
        ["multiswipe_west_north"] = {},
        ["multiswipe_west_north_east"] = {},
        ["multiswipe_west_south"] = {},
        ["multiswipe_west_south_east"] = {},
        ["multiswipe_west_south_east_north"] = {},
        ["one_finger_swipe_left_edge_down"] = {
            ["decrease_frontlight"] = 0,
        },
        ["one_finger_swipe_left_edge_up"] = {
            ["increase_frontlight"] = 0,
        },
        ["one_finger_swipe_right_edge_down"] = {
            ["decrease_frontlight_warmth"] = 0,
        },
        ["one_finger_swipe_right_edge_up"] = {
            ["increase_frontlight_warmth"] = 0,
        },
        ["one_finger_swipe_top_edge_left"] = {
            ["settings"] = {
                ["order"] = {
                    [1] = "toggle_touch_input",
                },
            },
            ["toggle_touch_input"] = true,
        },
        ["pinch_gesture"] = {},
        ["short_diagonal_swipe"] = {
            ["full_refresh"] = true,
        },
        ["spread_gesture"] = {},
        ["tap_left_bottom_corner"] = {
            ["toggle_frontlight"] = true,
        },
        ["tap_right_bottom_corner"] = {
            ["bandannotator_draw"] = true,
        },
        ["tap_top_left_corner"] = {
            ["toc"] = true,
        },
        ["tap_top_right_corner"] = {
            ["open_previous_document"] = true,
        },
        ["two_finger_swipe_east"] = {},
        ["two_finger_swipe_north"] = {},
        ["two_finger_swipe_northeast"] = {},
        ["two_finger_swipe_northwest"] = {},
        ["two_finger_swipe_south"] = {},
        ["two_finger_swipe_southeast"] = {},
        ["two_finger_swipe_southwest"] = {},
        ["two_finger_swipe_west"] = {},
    },
}
