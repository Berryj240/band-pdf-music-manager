--[[--
Band Speech Timer's words (pure Lua, no KOReader): time format and the cheesy message for each
8 seconds of a speech.
]]

local M = {}

M.MESSAGE_SECONDS = 8

--- 75 -> "1:15", 3725 -> "1:02:05"
function M.fmt(s)
    s = math.max(0, math.floor(tonumber(s) or 0))
    local h, m, sec = math.floor(s / 3600), math.floor(s / 60) % 60, s % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, sec) end
    return string.format("%d:%02d", m, sec)
end

M.MESSAGES = {
    "Every great speech begins with \"I'll keep this brief.\"",
    "Breathe in. Breathe out. Count those bars' rest.",
    "Champions don't check their watch. They check their stopwatch.",
    "Patience is a virtue. So is a short speech.",
    "Keep calm and tacet on.",
    "A speech is just a very long rest. Keep counting.",
    "Your lips are resting. Your spirit is not.",
    "Every second is a semiquaver of destiny.",
    "Stay in tune with your inner stopwatch.",
    "Hold that fermata of hope.",
    "\"And finally\" is a state of mind.",
    "Good things come to those who wait. So do raffle results.",
    "Be the crotchet you wish to see in the world.",
    "Rest your lips, not your hopes.",
    "Somewhere, a percussionist is counting too.",
    "Every speech ends. Probably.",
    "Eyes on the prize, mouthpiece in your pocket.",
    "Visualise the next bar. It's coming.",
    "Smile and nod. You are a professional.",
    "Clap at the end. The real end.",
    "You've practised for years for this moment. The playing bit, anyway.",
    "Great bands are built on great patience.",
    "The best is yet to come. Hopefully the march.",
    "Let the applause be your metronome.",
    "This too shall pass. Like the collection bucket.",
    "Inside every long speech is a short speech trying to get out.",
    "The tea urn believes in you.",
    "Trust the process. The process is thanking everyone.",
    "Every thank-you brings us closer to the encore.",
    "Stand tall. Sit still. Look interested.",
    "You are the conductor of your own destiny.",
    "Hope is the thing with valves.",
    "Keep your valves oiled and your dreams alive.",
    "Not all heroes wear capes. Some wear band jackets.",
    "Shine like a freshly polished bell.",
    "When life gives you a long speech, count the semibreves.",
    "Every minute here is a minute of character building.",
    "Remember: the speaker is nervous too. Probably.",
    "Somewhere a slide is drying out. Stay strong.",
    "Big breath. Big dreams. Big finish (soon).",
    "Is that a key change? No. It's another anecdote.",
    "The cornets are thinking about the pub.",
    "The basses have already found the biscuits.",
    "Somebody's reed has dried out by now.",
    "Check your music is the right way up. Go on.",
    "The percussion section has quietly moved on to the cake.",
    "Time flies when you're having fun. This is not that.",
    "Mute in, mute out. Look busy.",
    "A true professional can sit through anything. Even this.",
    "If in doubt, count in fours.",
    "Rest bars: the band's natural habitat.",
    "Tuning note, anyone? Just to be doing something.",
    "Fun fact: the encore is getting closer.",
    "Wiggle your toes. Circulation matters.",
    "Think of the first note. It's a lovely one.",
    "At least it's not a drum solo.",
    "Is it a thank-you list or a roll call?",
    "Remember to thank the person who made the sandwiches.",
    "Stay hydrated. Your instrument will thank you.",
    "You are one with the rest bar.",
    "Pretend you can hear a quiet bit coming.",
    "Somewhere there's a flag that needs holding. Not you. Phew.",
    "The conductor has that look again.",
    "Check your mouthpiece. Check it again.",
    "Don't look at the trombones. They're laughing.",
    "Ah, the sweet sound of someone else talking.",
    "Never underestimate a good long pause.",
    "Your jacket is still the smartest thing here.",
    "Stand by your stand.",
    "The band plays on. Eventually.",
    "Just a few more thank-yous. Probably.",
    "The raffle won't draw itself.",
    "Keep your face serene. The camera might be on.",
    "Breathe from the diaphragm. Or just breathe.",
    "Concentrate on not coughing.",
    "Is it hot in here, or is it the speech?",
    "Count the lights. Count the hats. Count the bars.",
    "Silence is golden. Rests are brass.",
    "Another day, another vote of thanks.",
    "Be ready. Be calm. Be unimpressed.",
    "Someone near you is also checking this.",
    "Never trust a speaker who says \"just one more thing\".",
    "The march is on your stand. It's waiting patiently, as should you.",
    "You could have been a soloist. Instead: you're standing here.",
    "Your lip will remember this.",
    "Keep smiling. The audience is looking.",
    "A quick scan of the room: yes, still the same room.",
    "Mentally rehearse your first bar. Twice.",
    "Every speech is shorter from the other side of the interval.",
    "Think of England. Or Wales. Or Scotland. Or the cake.",
    "Not long now. (That's what they said earlier.)",
    "Back straight, shoulders relaxed, eyes on the speaker's mouth.",
    "Your instrument is warm. Keep it that way.",
    "Is the speaker a brass player? We'd have been done by now.",
    "Pause. Reflect. Flex your fingers.",
    "The quieter it gets, the louder you'll play.",
    "If you can read this, the speech is still going.",
    "Lovely weather for a long speech.",
    "A moment of reflection: how many bars is that?",
    "Take comfort: the Last Post is much shorter.",
    "Somewhere a trophy is waiting to be handed over.",
    "That's a fine speech. Truly. Carry on.",
}

M.MILESTONES = {
    [60] = "One minute! Warming up nicely.",
    [120] = "Two minutes. Settling in for the long haul?",
    [180] = "Three minutes. The average hymn is shorter.",
    [300] = "Five minutes! A proper speech.",
    [420] = "Seven minutes. Someone, somewhere, is checking their watch.",
    [600] = "Ten minutes. A true marathon of gratitude.",
    [900] = "Fifteen minutes. Legends will speak of this speech.",
    [1200] = "Twenty minutes. Does anyone remember the next piece?",
    [1800] = "Half an hour! Check your stopwatch is still a stopwatch.",
}

local function gcd(a, b) while b ~= 0 do a, b = b, a % b end return a end

--- The message for this moment: changes every MESSAGE_SECONDS; a milestone minute gets its own while it
-- is the moment. `seed` (the stopwatch's start) makes each Kobo's order different.
function M.message(elapsed, seed)
    elapsed = math.max(0, elapsed or 0)
    local slot = math.floor(elapsed / M.MESSAGE_SECONDS)
    local from, to = slot * M.MESSAGE_SECONDS, (slot + 1) * M.MESSAGE_SECONDS
    for at, text in pairs(M.MILESTONES) do
        if at >= from and at < to then return text end
    end
    local n = #M.MESSAGES
    local step = math.floor(n / 3)          -- a step with no common factor with n: every message comes once before any repeats
    while gcd(step, n) ~= 1 do step = step + 1 end
    local start = math.floor(tonumber(seed) or 0) % n
    return M.MESSAGES[((start + slot * step) % n) + 1]
end

return M
