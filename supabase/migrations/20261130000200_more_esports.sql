-- Eleven more esports titles, for 1.0 and later like the rest. Their drawing is the kind's screen.
-- Every color keeps ink at 4.5:1 or better (activity_catalog.test.sql checks it).
insert into public.activities (slug, kind, label_en, label_es, emoji, sort_order, color, min_app_version) values
    ('minecraft', 'esports', 'Minecraft', 'Minecraft', '⛏️', 104, '#7CC46A', '1.0'),
    ('fortnite', 'esports', 'Fortnite', 'Fortnite', '🪂', 105, '#B39DF2', '1.0'),
    ('deadlock', 'esports', 'Deadlock', 'Deadlock', '🔮', 106, '#C9A66B', '1.0'),
    ('rocketleague', 'esports', 'Rocket League', 'Rocket League', '🚗', 107, '#5CB2F2', '1.0'),
    ('tekken', 'esports', 'Tekken', 'Tekken', '👊', 108, '#D9A3E8', '1.0'),
    ('streetfighter', 'esports', 'Street Fighter', 'Street Fighter', '🥋', 109, '#EE7A86', '1.0'),
    ('roblox', 'esports', 'Roblox', 'Roblox', '🧱', 110, '#A7B6C8', '1.0'),
    ('mariokart', 'esports', 'Mario Kart', 'Mario Kart', '🏎️', 111, '#F2CC4A', '1.0'),
    ('smash', 'esports', 'Super Smash Bros.', 'Super Smash Bros.', '💥', 112, '#F59AC9', '1.0'),
    ('overwatch', 'esports', 'Overwatch', 'Overwatch', '🛡️', 113, '#F7C08A', '1.0'),
    ('marvelrivals', 'esports', 'Marvel Rivals', 'Marvel Rivals', '🦸', 114, '#E8845C', '1.0');
