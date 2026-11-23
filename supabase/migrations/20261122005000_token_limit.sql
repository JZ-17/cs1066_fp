-- The daily token allowance, in one place.
--
-- The Edge Function enforces it and the app displays it. Those were two
-- separate numbers that could drift apart, and a screen promising an
-- allowance the server refuses is worse than no screen at all.

create or replace function public.generations_token_limit()
returns integer
language sql
immutable
as $$
    select 60000;
$$;

grant execute on function public.generations_token_limit() to authenticated, service_role;
