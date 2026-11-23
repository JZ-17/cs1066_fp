-- 100 words per deck.
--
-- Same shape as the deck limit, and here for the same reason. Every copy of
-- the app ships the same publishable key, so a check in Swift only stops
-- honest players.
--
-- 100 also matches the three decks that ship with the app, so a generated
-- deck and a hand built one have the same ceiling.
--
-- The count is taken per row. A single insert of 100 cards sees 0, 1, 2 and
-- so on as it goes, so a full deck in one request is fine and the 101st row
-- is what fails.

create or replace function public.enforce_card_limit()
returns trigger
language plpgsql
as $$
declare
    card_count integer;
begin
    select count(*) into card_count
    from public.cards
    where deck_id = new.deck_id;

    if card_count >= 100 then
        -- The app matches on this message, so do not reword it without
        -- changing the Swift side too.
        raise exception 'card_limit_reached'
            using errcode = 'check_violation',
                  hint = 'Delete a word before adding another.';
    end if;

    return new;
end;
$$;

create trigger cards_enforce_limit
    before insert on public.cards
    for each row
    execute function public.enforce_card_limit();
