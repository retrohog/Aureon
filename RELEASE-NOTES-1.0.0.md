<p align="center"><a href="https://github.com/retrohog/Aureon/releases/download/v1.0.0/Aureon-1.0.0.dmg"><img src="https://raw.githubusercontent.com/retrohog/Aureon/v1.0.0/assets/readme/btn-apple-silicon.svg" alt="Download for Apple Silicon Macs" height="48" /></a>&nbsp;<a href="https://github.com/retrohog/Aureon/releases/download/v1.0.0/Aureon-1.0.0-universal.dmg"><img src="https://raw.githubusercontent.com/retrohog/Aureon/v1.0.0/assets/readme/btn-intel.svg" alt="Download for Intel Macs" height="48" /></a>&nbsp;<a href="https://buymeacoffee.com/retrohog0327"><img src="https://raw.githubusercontent.com/retrohog/Aureon/v1.0.0/assets/readme/btn-coffee.svg" alt="Buy me a coffee" height="48" /></a><br /></p>

<img align="top" width="100%" src="https://raw.githubusercontent.com/retrohog/Aureon/main/assets/release-1.0/1-hero.svg" alt="Aureon 1.0. Albums on a shelf, karaoke and a new look. A headphone cable draws a large 1.0." /><img align="top" width="100%" src="https://raw.githubusercontent.com/retrohog/Aureon/main/assets/release-1.0/2-shelf.svg" alt="Albums, standing up. A shelf of coloured album spines with Blue Train pulled out to show its cover and songs." /><img align="top" width="100%" src="https://raw.githubusercontent.com/retrohog/Aureon/main/assets/release-1.0/3-notch.svg" alt="Lives in the notch. The player opens to the cover, lyric line, seek bar and controls, with a soft light in the colours of the cover: Edge light, Song line or Halo." /><img align="top" width="100%" src="https://raw.githubusercontent.com/retrohog/Aureon/main/assets/release-1.0/4-karaoke.svg" alt="Sing along. The words fill as you sing. A cable is the control: music only, whole song or voice only." /><img align="top" width="100%" src="https://raw.githubusercontent.com/retrohog/Aureon/main/assets/release-1.0/5-year.svg" alt="Your year, in one line. A cable rises and falls from January to December, higher in the months you listened most, with covers above it. Bring playlists from Spotify, Apple Music, CSV or M3U. A card tells you when there is a new version." /><img align="top" width="100%" src="https://raw.githubusercontent.com/retrohog/Aureon/main/assets/release-1.0/6-soulseek.svg" alt="All asked for at once. Songs arrive over several cables together; a slow or stuck sender is replaced by a faster one after ten seconds or under 400 KB/s." /><img align="top" width="100%" src="https://raw.githubusercontent.com/retrohog/Aureon/main/assets/release-1.0/7-paper.svg" alt="A new look: Paper, warm cream pages by day and dark by night, following your Mac. Next to it, the Customise panel that arranges the window." /><img align="top" width="100%" src="https://raw.githubusercontent.com/retrohog/Aureon/main/assets/release-1.0/8-receiver.svg" alt="Or the front of a hi-fi: the Receiver theme, with two needle meters, a tuning dial for a seek bar and a volume knob." /><img align="top" width="100%" src="https://raw.githubusercontent.com/retrohog/Aureon/main/assets/release-1.0/9-plug.svg" alt="Plug into 1.0. The cable plugs into a DAC. Free and open source, for macOS 13 Ventura or later." />

## Install

1. Download **Aureon-1.0.0.dmg** for Apple Silicon, or **Aureon-1.0.0-universal.dmg** for Intel Macs.
2. Drag **Aureon** to **Applications**. On first launch, right-click it and choose **Open**.

Coming from 0.6, install over it: your settings, playlists and likes stay.

Works on macOS 13 Ventura or later. Found a bug? [Open an issue](https://github.com/retrohog/Aureon/issues) with your Mac model, macOS version and what happened.

## What's new

Open a heading for the details.

<details>
<summary><b>Your albums, on a shelf</b></summary>

The Albums page has a third view. Every album stands on the shelf as a coloured spine, in the colours of its own cover. Click one and it slides out with its cover, its songs and a Play button.

- **A to Z** along the bottom jumps to a letter when the shelf is sorted by title or artist.
- **Sort and filter** as before: by artist, year, genre, quality or date added.
- **Click the cover** to open the full album page, with credits and the signal path.
- The grid and the list are still there. Switch between the three at the top right of the page.

</details>

<details>
<summary><b>Karaoke, your year and your playlists</b></summary>

**Karaoke.** Large words over the cover's colours, filling as they are sung, in a view that can fill the window; open it from the button beside lyrics on Now Playing, or with Command-K. Pull a cable to take the voice out or leave only the voice, on stereo songs at 44.1 or 48 kHz (not DSD, hi-res or surround files).

**Your year in music.** Your year drawn as a cable that rises in the months you listened most, with covers and a few stories, and you can save it as a picture. Open it from the listening report, with Command-K, or from Home in December and January.

**Bring your playlists.** Import a Spotify data export or CSV, Apple Music or iTunes XML, CSV, M3U or a pasted list from Import on Playlists, or drop the file on the window. Songs are matched against your library; you can change uncertain matches, and search Soulseek for missing songs one at a time or save them as a list.

</details>

<details>
<summary><b>The notch player and update cards</b></summary>

**A player in the notch.** The song sits around your MacBook's notch and opens to the cover, lyric line, seek bar and controls; screens without a notch get a small pill. It is on from the start and can be switched off in Settings, Mini player. A soft light along its lower edge takes the colours of the cover, as Edge light, Song line or Halo.

**Know when there is an update.** Aureon looks for a new version each time it opens, and a card offers Download, See what's new, Skip this version or Later. Aureon does not install it by itself.

</details>

<details>
<summary><b>Faster Soulseek downloads</b></summary>

- **Slow senders no longer hold up your list.** Every song is asked for at once; before, three slow ones kept all the others waiting.
- **Stuck in a queue? Aureon asks around.** After ten seconds of waiting, or of crawling under 400 KB/s, it asks other people for the same file. Whoever starts first sends it.
- **It finds those people itself.** When your search is long gone, it looks for the file again in the background.
- **A refusal is not the end.** The download goes on to the next person who has the file.
- **Refresh.** Search again without losing the list, or ask again for every download that waits or failed. A single song has its own "Find faster" button.
- **You can see who is fast.** Results show how quickly each person usually sends.
- **Playing hi-res from the network no longer stops downloads.** They wait only when the song is about to run dry.
- **Best match counts speed.** People with a free slot and a good connection come first, before a bigger file at a crawl.
- **Downloads keep their pace in the background**, also when the window is hidden and nothing is playing.

</details>

<details>
<summary><b>A tidier queue and buttons on every song</b></summary>

**The queue**

- **Everything lines up.** The tabs, covers, titles and buttons share the same margins, and the panel is as tall as the page beside it.
- **It opens and closes with its button.** The page makes room for the queue and takes all of it back when you close it.
- **Remove a song** with the button that shows when you point at it.
- **One line at the top** instead of a title over the tabs, with your place in the queue below it.

**Every song**

- **Play next, add to the queue, add to a playlist and like** are on every song of your library, on every page.
- **Drag to reorder** in the queue and in playlists.

</details>

<details>
<summary><b>A new look and the Receiver theme</b></summary>

Aureon opens in Paper: warm cream pages, a dark player bar and a coral accent, like the plug in the new icon. It follows your Mac between light and dark. Every other theme is where it was: Settings, Appearance, Colour.

**The setup comes up once for everyone**, also when you update. Pick a theme, your music folder, your output and your sidebar, or skip it. Your music, playlists and settings stay as they are.

**The Receiver theme.** The player as the front panel of a hi-fi receiver, light by day and lit amber at night.

- **The seek bar is a tuning dial**, with the times written on it and a needle at your place in the song. Drag the needle to seek.
- **The volume is a knob** you turn by dragging around it. Pressing it never makes the volume jump.
- **Two needle meters** show the left and the right channel.
- The covers on Home stand on a wooden shelf.

Every other theme can have the knob too: Customise, Player, Volume.

</details>

<details>
<summary><b>Customise the window</b></summary>

The new button beside Settings opens a panel next to your page, and every change shows at once.

- **Sidebar.** Wide with names, counts and your pins, small with icons, or hidden, on the left or the right. The button at the top left shows and hides it.
- **Home.** Drag the sections into your order and switch off the ones you don't want. Choose the cover size.
- **Player bar.** Choose the buttons, a slider or a knob for the volume, and whether the time on the right is the length or the time left.
- **Songs.** Pick and order the columns: cover, year, genre, plays, date added, file size and more.
- **Look.** Mode, colour, accent, sharp, soft or round corners, spacing and text size in one place.
- **Layouts.** Start from Standard, Browse, Queue open or Just music, or save your own. Undo takes back each change.

In a narrow window the volume button now opens the slider when there is no room for it in the bar.

</details>

<details>
<summary><b>A new icon and more speed</b></summary>

**A new icon.** A headphone cable that writes the letter a, with its plug at the end. The same mark is in the window and in the menu bar.

The launch animation is new too: the cable plugs into a DAC, its screen runs through covers from your own library, and the cable writes the rest of the name. A click or a key skips it, and it can be switched off in Settings, Appearance.

**Faster**

- **Large libraries open and search faster.** The library now has proper indexes, so finding a song no longer means reading through all of them. Your library is updated once, the first time you open 1.0.
- **Typing in the Songs filter stays smooth.** A word is looked up once, not again for every letter.
- **Less work while music plays.** A full buffer no longer makes the window redraw itself.
- **Long download lists scroll smoothly**, and Soulseek results ask the disk for much less.

</details>

## Fixes

### Soulseek downloads

- A download no longer waits for good when the other person's program was restarted and forgot its queue.
- Finished downloads reach your library even when another download is still queued.
- A cancelled or refused download can be started again from the search results.
- Downloads waiting in someone's queue are asked for again after a reconnect.
- "Pause all" stays paused while high-resolution music plays from the network.
- A download that ran out of disk space no longer leaves a damaged file behind.

### Sound output

- Choosing another output takes effect at once, also while a song is still opening.
- The Mac's output and Aureon's change together, whichever of the two you use. It can be switched off on the output's card in Sound.
- Exclusive access is given back when you leave an output. Before, it could stay locked, so no other app could play there.
- Picking an output ends Cast, Rooms or a speaker group that was playing in its place.

### Playback and library

- Choosing another song while paused now plays it.
- Shuffle and repeat are remembered after you quit.
- A short network drop no longer cuts off a streamed song when the connection is already back.
- Play Next works on a queue restored at launch: the songs go after the one that is waiting, not before it.
- Songs from cloud storage and music servers can be played again from History.
- Renaming a file by changing only capital letters no longer shows it as a duplicate. Before, removing that duplicate could put the only copy in the Trash.

<a href="https://buymeacoffee.com/retrohog0327"><img src="https://raw.githubusercontent.com/retrohog/Aureon/v1.0.0/assets/support.svg" alt="Enjoying Aureon? Buy me a coffee" width="100%" /></a>
