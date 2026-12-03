-- Delete accounts nobody comes back to.
--
-- Two clocks, because the two kinds of account are not worth the same:
--
--   anonymous, never signed up   180 days
--   has an email attached        365 days
--
-- An anonymous account is one install that opened the app and never came
-- back. Nobody can sign in to it, because there is nothing to sign in with,
-- so after six months it is a row that will never be read again. An account
-- with an email belongs to someone who can return to it, so it gets a year.
--
-- Deleting the user cascades to decks and decks cascade to cards, so one
-- delete takes the whole tree. That is also why this is worth being careful
-- about: there is no undo, and the decks go with it.

-- ---------------------------------------------------------------------------
-- When the app was last opened
-- ---------------------------------------------------------------------------
--
-- auth.users.last_sign_in_at is not the right clock. An anonymous user signs
-- in once, on first launch, and the session refreshes quietly after that. A
-- player could open the app every day for a year and still look like they
-- signed in once. So the app says when it is being used, and this records it.

create table public.account_activity (
    user_id uuid primary key references auth.users (id) on delete cascade,
    last_seen_at timestamptz not null default now()
);

alter table public.account_activity enable row level security;

-- A player can see their own row and nobody else's. Writes go through the
-- function below, not straight at the table.
create policy account_activity_select_own
    on public.account_activity for select
    to authenticated
    using (user_id = (select auth.uid()));

create index account_activity_last_seen_idx
    on public.account_activity (last_seen_at);

-- Existing accounts have no row yet. Give them one dated from whatever we do
-- know, so the first sweep does not delete someone for the crime of having
-- signed up before this table existed.
insert into public.account_activity (user_id, last_seen_at)
select id, greatest(coalesce(last_sign_in_at, created_at), created_at)
from auth.users
on conflict (user_id) do nothing;


-- ---------------------------------------------------------------------------
-- The app checking in
-- ---------------------------------------------------------------------------

create or replace function public.touch_last_seen()
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
    me uuid := auth.uid();
begin
    if me is null then
        raise exception 'not signed in' using errcode = 'insufficient_privilege';
    end if;

    insert into public.account_activity (user_id, last_seen_at)
    values (me, now())
    on conflict (user_id) do update set last_seen_at = now();
end;
$$;

revoke all on function public.touch_last_seen() from public, anon;
grant execute on function public.touch_last_seen() to authenticated;


-- ---------------------------------------------------------------------------
-- Who is up for deletion
-- ---------------------------------------------------------------------------
--
-- Separate from the delete on purpose. Being able to ask the question without
-- answering it destructively is the difference between a safe retention job
-- and a bad afternoon.

create or replace function public.accounts_past_retention(
    anon_days integer default 180,
    named_days integer default 365
)
returns table (
    user_id uuid,
    is_anonymous boolean,
    last_seen_at timestamptz,
    days_idle integer,
    decks bigint
)
language sql
security definer
set search_path = public, auth
as $$
    select
        u.id,
        u.email is null,
        a.last_seen_at,
        extract(day from now() - a.last_seen_at)::integer,
        (select count(*) from public.decks d where d.owner_id = u.id)
    from auth.users u
    join public.account_activity a on a.user_id = u.id
    where a.last_seen_at < now() - (
        case when u.email is null then anon_days else named_days end
        || ' days'
    )::interval
    order by a.last_seen_at;
$$;

-- Not for players. This reads every account.
revoke all on function public.accounts_past_retention(integer, integer)
    from public, anon, authenticated;


-- ---------------------------------------------------------------------------
-- The sweep
-- ---------------------------------------------------------------------------

create or replace function public.sweep_abandoned_accounts(
    anon_days integer default 180,
    named_days integer default 365,
    max_deletions integer default 5000
)
returns integer
language plpgsql
security definer
set search_path = public, auth
as $$
declare
    removed integer;
begin
    -- A cap, because this runs unattended and deletes real decks. If a bug
    -- ever made every account look idle, this is what stops it taking the
    -- whole table in one night. Hitting the cap is a signal to go and look,
    -- not something to raise silently.
    with doomed as (
        select user_id
        from public.accounts_past_retention(anon_days, named_days)
        limit max_deletions
    )
    delete from auth.users u
    using doomed
    where u.id = doomed.user_id;

    get diagnostics removed = row_count;
    return removed;
end;
$$;

revoke all on function public.sweep_abandoned_accounts(integer, integer, integer)
    from public, anon, authenticated;


-- ---------------------------------------------------------------------------
-- Running it
-- ---------------------------------------------------------------------------
--
-- pg_cron has to be enabled for the project. If it is not, this block leaves
-- the functions in place and says so rather than failing the migration: the
-- sweep can then be scheduled from the dashboard or called from anywhere
-- holding the service key.

do $$
begin
    create extension if not exists pg_cron;

    perform cron.unschedule('sweep-abandoned-accounts')
    where exists (
        select 1 from cron.job where jobname = 'sweep-abandoned-accounts'
    );

    perform cron.schedule(
        'sweep-abandoned-accounts',
        '17 4 * * *',
        $cron$select public.sweep_abandoned_accounts();$cron$
    );
exception when others then
    raise notice 'pg_cron not available (%). The sweep functions exist; schedule them by hand.', sqlerrm;
end;
$$;
