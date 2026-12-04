-- Illinois Tech (IIT) as an open campus. Students sign up with email codes (no SSO), and only the
-- exact domain hawk.illinoistech.edu counts: @illinoistech.edu staff addresses don't.
insert into public.universities (name, short_name, email_domain, sso_provider, signup_enabled, center_lat, center_lng, timezone)
values ('Illinois Institute of Technology', 'Illinois Tech', 'hawk.illinoistech.edu', null, true, 41.8349, -87.6270, 'America/Chicago')
on conflict (email_domain) do nothing;
