-- Let a player delete their own account.
--
-- Removing a row from auth.users needs more privilege than the publishable
-- key carries, so the app cannot do it directly. The usual answer is an Edge
-- Function holding the secret key. This does the same job without one.
--
-- security definer runs the body as the function's owner, which can write to
-- auth.users. The safety comes from the body, not the caller: it only ever
-- deletes auth.uid(), so a player can delete themselves and nobody else. The
-- id is never taken as an argument, because then it could be anyone's.
--
-- Deleting the user cascades to decks, and decks cascade to cards, so one
-- statement takes the whole tree.

create or replace function public.delete_my_account()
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

    delete from auth.users where id = me;
end;
$$;

-- Nobody gets this by default. Only a caller with a session.
revoke all on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;
