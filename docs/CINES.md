# Cines

Home → Cines: trailers and scenes from shows, movies and anime, one per screen, swiped up like reels (owner's request and drawing, 25 Nov 2026).

## Where the clips come from

The YouTube videos TMDB lists for each title (`{movie|tv}/{id}/videos`): trailers, teasers, clips, featurettes, openings and behind the scenes. These are mostly the official uploads from Netflix, Crunchyroll and the studios. A title comes with one clip at a time, one you haven't had; the next time it comes with another kind. A title you've finished shows its scenes, not its trailer. One you're part-way through is left out, so nothing is spoiled.

The titles behind each tab:

- **For you.** Each round takes a few titles from each of these sources:
  - **titles like ones you loved,** or watched lately ("Because you loved Dark");
  - **your diary:** Planned, and finished titles you liked;
  - **trending** this week, and **coming** or just out;
  - **a genre you like,** and **highly rated** titles with many votes;
  - **something different:** one from outside your genres.
- **Shows, Movies:** trending, popular, and new or coming.
- **Anime:** Japanese animation by popularity, shows and films, and new shows.

Within a source, the titles that suit your diary are likelier, with some chance in it, and neighbours differ in genre and kind. Each source goes on from the page it was left at. Code: `ios/App/Networking/CinesFeed.swift`.

## What it remembers

Since 24 December 2026 (owner: "I keep on seeing same video on them everyday or after few scrolls") Cines keeps what it has shown, on the iPhone (`ios/App/Networking/CinesMemory.swift`):

- **A clip that was on screen never comes again,** nor the same trailer from another channel.
- **Its title rests:** 4 days, then 10, 25 and 60; sooner if you watched it or planned it, later if you swiped it away.
- **What you watch to the end, skip, plan and open** changes which titles and genres come.
- **Not for me** hides a title for good and makes its kind come less. Hidden titles lists them, with Show again.
- **Start fresh** lets clips you've seen come again. Hidden titles stay hidden, and your taste is kept.
- **After 20 minutes away,** Cines opens on new clips instead of the one you left.

Whole episodes, podcasts and Blu-ray promos are left out.

## The official channels

TMDB lists mostly trailers, so Cines also reads the official YouTube channels themselves (owner's call, 25 Nov 2026, as the anime.com app does). Their public feeds need no key and have no quota. Each channel gives two feeds of about 15 videos each: its newest long videos and its newest Shorts. Code: `ios/App/Networking/CinesChannels.swift`.

- **The channels:**
  - **Shows and films:** Netflix, Netflix K-Content, Prime Video, Disney+, HBO, Apple TV, Hulu, Paramount+, Peacock, A24, Universal Pictures, Sony Pictures and Marvel.
  - **Anime:** Netflix Anime, Crunchyroll, Muse Asia, Aniplex USA, TOHO animation, GKIDS and KyoaniChannel (Kyoto Animation; its titles are in Japanese, so the name in 「」 is matched against TMDB's original titles).
- **How videos are read:** two channels at a time as the feed loads, the one read longest ago first.
- **Matching a video to its title:** the video's title is read for names:
  - the parts between "|" ("Scene | Kakegurui | Clip | Netflix Anime" gives Kakegurui);
  - a Short's hashtags ("#BlueBox" gives Blue Box);
  - a name in capitals inside a sentence.

  Words like Clip and Trailer, and channel names, are dropped. "Season 3" and a trailing number are tried without.

  Each name is searched on TMDB. A video joins the feed only when TMDB has a title by that very name (or its best match is clearly the same), so Plan adds the right title. An anime channel's videos match anime only, and channel promos are left out.
- **Mixing:** up to four channel clips a round are mixed in with TMDB's, in every tab (each tab keeps its kind). A Short is vertical and fills the player's height.

The feeds hold only each channel's newest videos.

## With a YouTube key

TwilDiary's YouTube Data API key is built in the way the TMDB key is: `TWILDIARY_YOUTUBE_KEY` is filled from the repository secret of the same name when the IPA is built, and it's never in git. Your own key can be added instead on Settings → APIs → YouTube, where it's kept in the Keychain. Code: `ios/App/Networking/CinesYouTube.swift`.

With a key, Cines:

- **checks each batch of clips before they show** (1 unit for up to 50): whether YouTube lets them play in the app, whether they're public, and whether they're blocked in your country. Clips that fail never appear.
- **reads back through each channel's uploads and Shorts,** 50 at a time (1 unit a page), not just the newest 15. Channels with older videos left come round again.
- **searches YouTube for scenes** from one title in your diary each time For you loads more (Planned first). Each search costs 100 units, and there are at most 30 a day. A video is kept when its title names the show and it isn't a reaction, review, edit or the like; the official channels' come first.

The free quota is 10,000 units a day. When YouTube says it's used up, Cines carries on without the key until the next day.

## Playing

The clips play in YouTube's own embedded player (the IFrame API) in one web view that moves from page to page (`ios/App/Screens/CinesPlayer.swift`). It's set up the way YouTubePlayerKit 2.0.5 does it:

- the page is loaded at `https://<bundle id>`, and that address is given to the player as its `origin`;
- playback is inline, with no tap needed to start.

Nothing is downloaded or re-hosted.

The layout (owner's drawings, 25 Nov and 24 Dec 2026):

- **A wide clip** plays centred on the screen, or as near the centre as clears the buttons (`CinesView.centre`). The owner kept this place when the rest was redrawn: nothing moves the video to make room. The player is just the size of the video (16:9), over a soft glow of its own picture.
- **More of the same title** sits sideways from a wide clip: swipe left on the video. Dots show which one it is.
- **Turned sideways,** a wide clip fills the screen (`CinesTurned`). Its title and bar fade after three seconds. Turning back, or the arrow, returns to the page. A Short stays upright.
- **A Short** fills the screen. Its tabs, buttons and title show when it starts and fade after three seconds (owner's call: a personal app). A tap brings them back, and they stay while it's paused.
- **Nothing of YouTube's over the video** (owner's call, 25 Nov 2026), done the way youtube_player_flutter 4.0.0 does it on iOS: YouTube's controls are off and taps don't reach its player (a tap pauses or plays, with a play button of ours while paused), and a style sheet injected into YouTube's embed frame at document start hides YouTube's own parts: logo, title, channel, Share, Watch later, "More videos", related videos, end screen and info cards (that library's list), plus the controls bars, big play button and spinner (added here). YouTube doesn't document these names, so one may stop matching when it changes its player; hiding them is outside YouTube's terms (a personal app).

One tap pauses, two plan the title, and a held finger plays at 2×. The bar shows the time while you drag it.

A trailer that ends goes on to the next clip; Next clip by itself in ••• turns that off. Shorts start again. Cines remembers whether you had the sound on (YouTube starts muted, and the sound comes on as it plays).

Only English videos are used; anime may also use Japanese ones, with English first. Before a clip comes on screen, YouTube's public oEmbed lookup is asked about it and the next few. A video whose uploader switched embedding off, or that was taken down, is dropped from the feed and left out from then on. If YouTube still refuses a clip while it plays (for example, a region block), the feed moves on to the next one.

## The buttons

On the right (`ios/App/Screens/CinesView.swift`):

- **Plan:** adds the title to Planned, the same way Search's + does. While the title is Planned, it shows a green tick, and a tap takes it back out (to Trash, after asking). A title you're watching or have watched shows its state instead.
- **Details:** opens the title's page.
- **Sound:** turns the sound on or off.

(Share was taken out, owner's call, 25 Nov 2026.)

Bottom left: why the clip is here, the title, its score, "Show · year · genres", a synopsis that opens with a tap, and what the clip is and who posted it. At the top: back, then For you, Shows, Movies and Anime as plain text tabs, and •••: Not for me, Next clip by itself, Hidden titles and Start fresh.

The page's pieces are in `ios/App/Screens/CinesParts.swift`. The screen tests (`ios/UITests/CinesTests.swift`) use fixed clips and a pretend player (`CinesSample.swift`, never in a release).
