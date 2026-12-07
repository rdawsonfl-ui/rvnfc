-- LeadsNFC v1 schema (Dec 4 2026). Lives in the CarsNFC Supabase project
-- (ogyqghrcybkwxxxevdlz) for now. EVERYTHING is prefixed leads_ and has no
-- foreign keys into any other app's tables, so it can be copied out to its own
-- Supabase project later (pg_dump -t 'public.leads_*').
-- Logins share this project's auth.users with CarsNFC/HomeNFC/MedsNFC; a user
-- is a LeadsNFC business only if they have a leads_businesses row.

-- Admins (Rich). Checked by leads_is_admin().
create table if not exists public.leads_admins (
  user_id uuid primary key,
  created_at timestamptz not null default now()
);
alter table public.leads_admins enable row level security;
drop policy if exists leads_admins_self on public.leads_admins;
create policy leads_admins_self on public.leads_admins for select to authenticated using (user_id = auth.uid());

create or replace function public.leads_is_admin() returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists(select 1 from public.leads_admins where user_id = auth.uid());
$$;

-- Industries: Rich's ongoing dropdown (Cars, RVs, Boats...). Each one sets the
-- stand wording, interest buttons and the follow-up text template.
create table if not exists public.leads_industries (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  headline    text not null default 'Tap below and we''ll text you',
  button_text text not null default 'Text Me Info',
  interests   text[] not null default '{}',
  followup    text not null default 'Hi {name}, this is {rep} from {company}. Thanks for stopping by! ',
  sort        integer not null default 100,
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);
alter table public.leads_industries enable row level security;
drop policy if exists leads_ind_read on public.leads_industries;
create policy leads_ind_read on public.leads_industries for select to anon, authenticated using (true);
drop policy if exists leads_ind_admin on public.leads_industries;
create policy leads_ind_admin on public.leads_industries for all to authenticated using (public.leads_is_admin()) with check (public.leads_is_admin());

-- Businesses: one row per signed-up business owner (id = auth uid).
create table if not exists public.leads_businesses (
  id           uuid primary key,
  company      text not null default '',
  rep_name     text not null default '',
  phone        text not null default '',
  email        text not null default '',
  website      text not null default '',
  industry_id  uuid references public.leads_industries(id) on delete set null,
  created_at   timestamptz not null default now()
);
alter table public.leads_businesses enable row level security;
drop policy if exists leads_biz_own on public.leads_businesses;
create policy leads_biz_own on public.leads_businesses for all to authenticated
  using (id = auth.uid() or public.leads_is_admin()) with check (id = auth.uid() or public.leads_is_admin());

-- Shows/events (Hershey RV Show, Spring Boat Expo...), so leads group by show.
create table if not exists public.leads_events (
  id           uuid primary key default gen_random_uuid(),
  business_id  uuid not null references public.leads_businesses(id) on delete cascade,
  name         text not null,
  starts_on    date,
  ends_on      date,
  created_at   timestamptz not null default now()
);
create index if not exists leads_events_biz on public.leads_events(business_id);
alter table public.leads_events enable row level security;
drop policy if exists leads_ev_own on public.leads_events;
create policy leads_ev_own on public.leads_events for all to authenticated
  using (business_id = auth.uid() or public.leads_is_admin()) with check (business_id = auth.uid() or public.leads_is_admin());

-- Stands: each tap stand / tag. Named after what it sits on ("2025 Grand Design 22RB", "Booth 112").
create table if not exists public.leads_stands (
  id           uuid primary key default gen_random_uuid(),
  business_id  uuid not null references public.leads_businesses(id) on delete cascade,
  event_id     uuid references public.leads_events(id) on delete set null,
  industry_id  uuid references public.leads_industries(id) on delete set null,
  token        text not null unique default substr(replace(gen_random_uuid()::text,'-',''),1,10),
  title        text not null default '',
  subtitle     text not null default '',
  photo_url    text not null default '',
  link_url     text not null default '',
  giveaway     text not null default '',
  tap_count    integer not null default 0,
  last_tap_at  timestamptz,
  active       boolean not null default true,
  created_at   timestamptz not null default now()
);
create index if not exists leads_stands_biz on public.leads_stands(business_id);
alter table public.leads_stands enable row level security;
drop policy if exists leads_st_own on public.leads_stands;
create policy leads_st_own on public.leads_stands for all to authenticated
  using (business_id = auth.uid() or public.leads_is_admin()) with check (business_id = auth.uid() or public.leads_is_admin());

-- Leads. Written only through leads_submit (anon); read by the owning business.
create table if not exists public.leads_leads (
  id           uuid primary key default gen_random_uuid(),
  business_id  uuid not null references public.leads_businesses(id) on delete cascade,
  stand_id     uuid references public.leads_stands(id) on delete set null,
  event_id     uuid references public.leads_events(id) on delete set null,
  stand_title  text not null default '',
  phone        text not null,
  name         text not null default '',
  interests    text[] not null default '{}',
  giveaway     boolean not null default false,
  contacted_at timestamptz,
  created_at   timestamptz not null default now()
);
create index if not exists leads_leads_biz on public.leads_leads(business_id, created_at desc);
create unique index if not exists leads_leads_dedupe on public.leads_leads(stand_id, phone);
alter table public.leads_leads enable row level security;
drop policy if exists leads_ld_own on public.leads_leads;
create policy leads_ld_own on public.leads_leads for select to authenticated
  using (business_id = auth.uid() or public.leads_is_admin());
drop policy if exists leads_ld_upd on public.leads_leads;
create policy leads_ld_upd on public.leads_leads for update to authenticated
  using (business_id = auth.uid() or public.leads_is_admin()) with check (business_id = auth.uid() or public.leads_is_admin());
drop policy if exists leads_ld_del on public.leads_leads;
create policy leads_ld_del on public.leads_leads for delete to authenticated
  using (business_id = auth.uid() or public.leads_is_admin());

-- Public stand page data (anon). p_log=true counts a tap.
create or replace function public.leads_get_stand(p_token text, p_log boolean default true)
returns json language plpgsql security definer set search_path to 'public' as $$
declare s record; b record; i record;
begin
  select * into s from public.leads_stands where token = p_token and active limit 1;
  if not found then return null; end if;
  if p_log then
    update public.leads_stands set tap_count = tap_count + 1, last_tap_at = now() where id = s.id;
  end if;
  select company, rep_name, phone, website into b from public.leads_businesses where id = s.business_id;
  select name, headline, button_text, interests into i from public.leads_industries where id = s.industry_id;
  return json_build_object(
    'token', s.token, 'title', s.title, 'subtitle', s.subtitle, 'photo_url', s.photo_url,
    'link_url', s.link_url, 'giveaway', s.giveaway,
    'company', coalesce(b.company,''), 'rep_name', coalesce(b.rep_name,''), 'phone', coalesce(b.phone,''),
    'website', coalesce(b.website,''),
    'industry', coalesce(i.name,''), 'headline', coalesce(i.headline,'Tap below and we''ll text you'),
    'button_text', coalesce(i.button_text,'Text Me Info'), 'interests', coalesce(i.interests,'{}'::text[]));
end; $$;

-- Lead sign-up from the stand page (anon). Returns 'ok' | 'bad_phone' | 'not_found' | 'full'.
create or replace function public.leads_submit(p_token text, p_phone text, p_name text default '',
  p_interests text[] default '{}', p_giveaway boolean default false)
returns text language plpgsql security definer set search_path to 'public' as $$
declare v_d text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); s record; v_n integer;
begin
  if length(v_d) = 11 and left(v_d,1) = '1' then v_d := substr(v_d,2); end if;
  if length(v_d) <> 10 or left(v_d,1) in ('0','1') then return 'bad_phone'; end if;
  select * into s from public.leads_stands where token = p_token and active limit 1;
  if not found then return 'not_found'; end if;
  select count(*) into v_n from public.leads_leads where stand_id = s.id;
  if v_n >= 5000 then return 'full'; end if;
  insert into public.leads_leads (business_id, stand_id, event_id, stand_title, phone, name, interests, giveaway)
  values (s.business_id, s.id, s.event_id, s.title, v_d, left(trim(coalesce(p_name,'')),80),
          coalesce((select array_agg(left(x,40)) from unnest(p_interests[1:12]) x), '{}'), coalesce(p_giveaway,false))
  on conflict (stand_id, phone) do update
    set name = case when excluded.name <> '' then excluded.name else leads_leads.name end,
        interests = (select coalesce(array_agg(distinct y),'{}') from unnest(leads_leads.interests || excluded.interests) y),
        giveaway = leads_leads.giveaway or excluded.giveaway;
  return 'ok';
end; $$;

revoke all on function public.leads_get_stand(text, boolean) from public;
revoke all on function public.leads_submit(text, text, text, text[], boolean) from public;
grant execute on function public.leads_get_stand(text, boolean) to anon, authenticated;
grant execute on function public.leads_submit(text, text, text, text[], boolean) to anon, authenticated;
grant execute on function public.leads_is_admin() to authenticated;

-- Rich as admin + starter industries
insert into public.leads_admins(user_id) values ('9a79bce1-3f61-4cac-88d9-cedd52ff1440') on conflict do nothing;
insert into public.leads_industries (name, headline, button_text, interests, followup, sort)
select * from (values
 ('RVs', 'Like this RV? Get show specials by text', 'Text Me Show Specials',
   array['Price','Financing','Floor plan','Trade-in'],
   'Hi {name}, this is {rep} with {company}. Thanks for checking out the {stand} at the show! ', 10),
 ('Cars & Trucks', 'Interested in this vehicle?', 'Text Me Info',
   array['Price','Test drive','Financing','Trade-in value'],
   'Hi {name}, this is {rep} at {company}. Thanks for looking at the {stand}! ', 20),
 ('Boats', 'Like this boat? Get show pricing by text', 'Text Me Show Pricing',
   array['Price','Financing','Specs','Sea trial'],
   'Hi {name}, this is {rep} with {company}. Thanks for stopping by the {stand}! ', 30),
 ('Home Shows', 'Want a free estimate?', 'Text Me',
   array['Free estimate','Pricing','Brochure','Book a visit'],
   'Hi {name}, this is {rep} with {company}. Thanks for visiting our booth at the home show! ', 40),
 ('Trade Shows', 'Want more info?', 'Text Me Info',
   array['Pricing','Demo','Brochure','Call me'],
   'Hi {name}, this is {rep} with {company}. Great meeting you at the show! ', 50)
) v(name, headline, button_text, interests, followup, sort)
where not exists (select 1 from public.leads_industries);

-- Dec 4 2026 (later), migration leadsnfc_unit_details: stands get price,
-- was_price, stock_no, warranty, features (one per line), specs jsonb, photos
-- text[] (up to 5; photo_url kept = first photo). Industries get spec_fields
-- (the spec boxes shown for that industry). leads_get_stand returns them all.

-- Dec 4 2026, migration leadsnfc_saved_lists: "Save This RV". leads_lists +
-- leads_list_items (no direct access; RLS on, no policies) used only through
-- leads_list_save / leads_list_unsave / leads_list_get / leads_list_update
-- (anon). leads_stands.save_count, leads_industries.save_label.
-- leads_my_stand_stats() gives a business saves + love/maybe/no per stand
-- (never notes).

-- Dec 4 2026, migration leadsnfc_stand_video: leads_stands.video_url (uploaded
-- file in public bucket leads-videos, 50 MB cap, owner-folder write policies;
-- or a pasted YouTube/Vimeo/Facebook link). leads_get_stand returns it.

-- Dec 6 2026 (migration leads_submit_known): returning-visitor auto-log.
-- Logs a lead with no form ONLY if this phone already opted in with the same
-- business; returns 'new_business' otherwise. Granted to anon.
-- create or replace function public.leads_submit_known(p_token text, p_phone text, p_name text default '') returns text ...

-- Dec 7 2026 (migration rvnfc_models_and_sales): RV model per stand and sales.
-- leads_stands: rv_year, rv_make, rv_model, rv_floorplan, rv_type, unit_since
--   (when the current RV went on the stand). leads_leads: rv_year/make/model/
--   floorplan, copied from the stand on insert (trigger leads_lead_rv).
-- leads_taps: one row per counted tap with the RV on the stand at that moment
--   (trigger leads_log_tap, after update of tap_count; errors swallowed so a
--   tap never fails). Owner select only.
-- leads_sales: Mark as Sold snapshot (unit, price, buyer lead, taps, leads,
--   listed_at). Owner full access via RLS.

-- Dec 7 2026 (migration rvnfc_salesman_cards): salesman buyer cards.
-- leads_salesmen (rep_token = secret salesman link /?rep=, no login),
-- leads_cards (/?c=TOKEN; blank until a salesman sets it up for a buyer),
-- leads_card_items (RVs on a card, snap = what it was when added),
-- leads_card_events (open / view / tapped / added). leads_leads.card_id,
-- salesman_id. Anon RPCs: leads_card_get, leads_card_setup, leads_card_add,
-- leads_card_remove, leads_card_tap, leads_card_view, leads_rep_get.
