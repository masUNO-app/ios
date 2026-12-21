-- Four more campuses (no app change): UIUC, NIU, College of DuPage and Boston University, named and
-- placed like the Chicagoland five in 20261208000100. Two new cities on the Online view, Champaign and
-- Boston, and Princeton's campus moves to a New York city (Princeton was added to the drawing by hand).
--
-- A school whose first student already signed up has a campus made for its domain (`auto_created`,
-- placeholder name, Illinois Tech's place): it is named and placed here instead of skipped, so its
-- students stay where they are. Region and `signup_enabled` are left as they are.

-- 1. Cities on the drawing (x = (lng + 180) / 360, y = (80 - lat) / 140) --------------------------

insert into public.online_map_places (id, kind, parent_id, name, x, y, span) values
    ('champaign', 'city', 'us', 'Champaign', 0.2549, 0.2849, null),
    ('boston', 'city', 'us', 'Boston', 0.3026, 0.2689, null),
    ('new-york', 'city', 'us', 'New York', 0.2944, 0.2806, null)
on conflict (id) do nothing;

update public.universities set city = 'new-york' where city = 'princeton';
delete from public.online_map_places p
where p.id = 'princeton' and not exists (select 1 from public.universities u where u.city = p.id);

-- 2. The campuses --------------------------------------------------------------------------------

-- NIU students are Z-ID@students.niu.edu; COD students are @dupage.edu.
insert into public.universities (name, short_name, email_domain, sso_provider, signup_enabled, is_demo,
                                 center_lat, center_lng, timezone, region, country, city)
values
    ('University of Illinois Urbana-Champaign', 'UIUC', 'illinois.edu', null, true, false, 40.1075, -88.2272, 'America/Chicago', 'global', 'us', 'champaign'),
    ('Northern Illinois University', 'NIU', 'students.niu.edu', null, true, false, 41.9340, -88.7710, 'America/Chicago', 'global', 'us', 'chicagoland'),
    ('College of DuPage', 'COD', 'dupage.edu', null, true, false, 41.8410, -88.0730, 'America/Chicago', 'global', 'us', 'chicagoland'),
    ('Boston University', 'BU', 'bu.edu', null, true, false, 42.3505, -71.1054, 'America/New_York', 'global', 'us', 'boston')
on conflict (email_domain) do update set
    name = excluded.name, short_name = excluded.short_name,
    center_lat = excluded.center_lat, center_lng = excluded.center_lng, timezone = excluded.timezone,
    country = excluded.country, city = excluded.city, auto_created = false
where not public.universities.is_demo;

-- 3. Their other domains (20261215000000) ----------------------------------------------------------

-- Staff and older addresses land on the same campus instead of opening a second one: `niu.edu`
-- (staff), `cod.edu` (the college's other domain) and `uiuc.edu` (UIUC's old one). Skipped if the
-- domain is already a campus of its own.
insert into private.campus_email_domains (domain, university_id)
select d.domain, u.id
from (values ('niu.edu', 'students.niu.edu'), ('cod.edu', 'dupage.edu'), ('uiuc.edu', 'illinois.edu')) d(domain, campus)
join public.universities u on u.email_domain = d.campus
where not exists (select 1 from public.universities o where o.email_domain = d.domain)
on conflict (domain) do nothing;
