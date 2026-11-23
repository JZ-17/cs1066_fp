-- Record what a generation actually cost, and let the app read its own usage.
--
-- Counting generations treats a ten word deck the same as a hundred word one,
-- which is roughly a tenfold difference. Tokens are what Google meters, so
-- tokens are what we should meter.
--
-- Both calls are summed into one row: the build pass and the repair pass. The
-- repair pass is usually the expensive half, because the whole deck goes into
-- its prompt.

alter table public.generations
    add column input_tokens integer not null default 0,
    add column output_tokens integer not null default 0,
    add column total_tokens integer not null default 0;

-- The project wide check asks "how many generations have there been recently",
-- across all owners, so it needs an index that does not start with owner_id.
--
-- Google's limits are per project, not per user. A per user cap keeps one
-- player from taking everything, but fifty players with a fair share each can
-- still exhaust the project. This index backs the circuit breaker for that.
create index generations_recent_idx on public.generations (created_at desc);

-- What the caller has spent in the last day, for showing in the app.
create or replace function public.generations_tokens_used()
returns integer
language sql
stable
security definer
set search_path = public
as $$
    select coalesce(sum(total_tokens), 0)::int
    from public.generations
    where owner_id = auth.uid()
      and created_at > now() - interval '24 hours';
$$;

revoke all on function public.generations_tokens_used() from public, anon;
grant execute on function public.generations_tokens_used() to authenticated;
