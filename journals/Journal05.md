# Journal 05

## General Feedback from TF in Section
*   Talked about how messy of a tasks LLM evaluations for card generation would be for the project overall. Said that we would brainstorm greater ideas and then follow back when we have better ideas
*   Only major things left would be Applovin integration and also connecting the deck generator LLM call
*   Decided that we would token limit each user per day, instead of doing so by call. This way users cannot conduct crazy calls on my dime

## Describe, for each piece of peer/mentor feedback that you wrote in your section notebook, how you addressed or plan to address it.

During section, my TF and I primarily discussed the conundrum of what to do and how to officially evaluate the deck generator portion of the project. We concluded that we would both come up with some ideas and then circle back eventually. Currently, for the deck generator, I have a two-LLM system, with one generating the initial deck and the next checking that deck and editing its hints to ensure better correctness.

At this point as a prototype, to ground the datasets and evaluate everything correctly, I have created some dirty datasets and established which hints are dirty in them, along with the clean datasets we already had. Using these, we test how successful the evaluator is at both catching bad hints and leaving good ones alone.

Beyond the deck generator, I made significant progress developing the Supabase backend that lets users log in and store their custom decks. Users can also play their saved decks offline, though editing them still needs a connection. While there are some scenarios that still need to be manually tested here (I could not test them immediately because I was rate limited by the free version of the software; the part I am looking to test is primarily the account link portion), it seems that the Supabase portion of this project is largely done. The UI and the game logic are also largely complete.

The only things that remain in this project are finishing the deck generation, the Applovin portion, and some minor testing of Supabase.

I landed my first super day today too. Hoping to get employed!!

## Questions to Ask
1.  Do you think my attempt at grounding the LLM system is valid?