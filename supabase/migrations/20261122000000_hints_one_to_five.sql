-- Allow one to five hints per card, instead of insisting on five.
--
-- Five was right while decks only came from the generator, which always
-- writes five. Now that a player can type a card in by hand, demanding five
-- means they cannot save until they have thought of all five, which is a poor
-- way to treat someone halfway through an idea.
--
-- The rules that stay: at least one hint, never more than five, nothing null,
-- and nothing that is empty or only whitespace. A card with no usable hint
-- would leave an imposter holding nothing.

create or replace function public.valid_hints(h text[])
returns boolean
language sql
immutable
as $$
    select coalesce(array_length(h, 1), 0) between 1 and 5
       and array_position(h, null) is null
       and not exists (select 1 from unnest(h) x where x ~ '^\s*$');
$$;

alter table public.cards drop constraint cards_hints_check;

alter table public.cards add constraint cards_hints_check
    check (public.valid_hints(hints));
