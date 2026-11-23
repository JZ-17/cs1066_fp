-- A log of deck generations, and the daily cap built on it.
--
-- Generating a deck costs real money, and an app anyone can download is an
-- app anyone can point a script at. The cap is Janet's suggestion from the
-- section review: a few per day per account is plenty for playing, and puts
-- a ceiling on what one person can spend.
--
-- Rows are written by the Edge Function, which holds the secret key. There is
-- deliberately no insert policy for players: nothing they can do with the
-- publishable key should be able to add a row here, because adding rows is
-- how you would hide a generation from the count.

create table public.generations (
    id uuid primary key default gen_random_uuid(),
    owner_id uuid not null references auth.users (id) on delete cascade,

    -- Kept so a player can see what they asked for, and so a bad topic can be
    -- looked at later without digging through model logs.
    topic text,
    word_count integer,

    -- Whether it finished. A failed attempt still counts, otherwise a script
    -- could burn tokens for free by making the generation fail.
    succeeded boolean not null default true,

    created_at timestamptz not null default now()
);

-- The quota question is always "this owner, recently", so the index matches.
create index generations_owner_recent_idx
    on public.generations (owner_id, created_at desc);

alter table public.generations enable row level security;

-- Readable, so the app can show how many are left. Not writable.
create policy "read own generations"
    on public.generations for select
    to authenticated
    using ((select auth.uid()) = owner_id);

-- How many generations the caller has used in the last day.
--
-- A rolling 24 hours rather than a calendar day. A midnight reset invites
-- someone to burn three at 23:59 and three more a minute later, and "you can
-- go again in four hours" is a kinder thing to tell someone than a date.
create or replace function public.generations_used()
returns integer
language sql
stable
security definer
set search_path = public
as $$
    select count(*)::int
    from public.generations
    where owner_id = auth.uid()
      and created_at > now() - interval '24 hours';
$$;

revoke all on function public.generations_used() from public, anon;
grant execute on function public.generations_used() to authenticated;

-- When the oldest of the recent generations falls out of the window, which is
-- when the player gets another one back.
create or replace function public.generations_next_free()
returns timestamptz
language sql
stable
security definer
set search_path = public
as $$
    select min(created_at) + interval '24 hours'
    from public.generations
    where owner_id = auth.uid()
      and created_at > now() - interval '24 hours';
$$;

revoke all on function public.generations_next_free() from public, anon;
grant execute on function public.generations_next_free() to authenticated;
