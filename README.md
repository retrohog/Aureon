<div align="center">

<img src="assets/banner.svg" alt="Aureon: bit-perfect music, from file to your DAC" width="100%" />

<br/><br/>

<a href="https://github.com/retrohog/Aureon/releases/latest"><img src="assets/readme/btn-download.svg" alt="Download for Mac" height="48" /></a>&nbsp;
<a href="RELEASE-NOTES-1.0.0.md"><img src="assets/readme/btn-new.svg" alt="What's new in 1.0" height="48" /></a>&nbsp;
<a href="https://buymeacoffee.com/retrohog0327"><img src="assets/readme/btn-coffee.svg" alt="Buy me a coffee" height="48" /></a>

<img src="assets/readme/facts.svg" alt="macOS 13 or later. Apple Silicon and Intel. Built with Swift. Free, MIT licence." width="620" />

<br/><br/>

<img src="Docs/images/1.0/shelf.webp" alt="Aureon: albums on a shelf as coloured spines, with Blue Train pulled out to show its cover and songs" width="100%" />

</div>

**Aureon is a native macOS music player that does not touch your files on the way to the DAC.** Tracks are decoded at
their own sample rate and bit depth into 32-bit integers, a lock-free ring buffer feeds the DAC callback, and the
signal-path view shows every stage in the chain. Upsampling, EQ, crossfeed, room correction and DSD are there when you
switch them on; when they are off they are out of the path, not set to neutral.

> **Version 1.0.** What could not be verified without special hardware, accounts or signing is listed under
> [Known issues](#known-issues) and [Not verified](#not-verified-on-real-hardware-or-accounts).
>
> **Platforms:** **Apple Silicon and Intel Macs, macOS 13 Ventura or later**. The app is not notarised yet, so the first
> launch needs right-click → **Open**.

<br/>

<a name="highlights"></a>

<h3><img src="assets/readme/h-highlights.svg" alt="Highlights" width="100%" /></h3>

<p align="center">
<img src="assets/readme/c-bits.svg" alt="Bit-perfect by default. FLAC, ALAC, WAV, AIFF and WavPack at their own rate and depth, gapless, with exclusive mode." width="49%" />
<img src="assets/readme/c-path.svg" alt="Signal path you can see. Every stage is shown, and the first one that changes a sample is marked." width="49%" />
<img src="assets/readme/c-shelf.svg" alt="Your albums on a shelf. Every album is a coloured spine. Pull one out for its cover and songs." width="49%" />
<img src="assets/readme/c-receiver.svg" alt="Themes with character. Paper follows your Mac between light and dark. Receiver turns the player into a hi-fi." width="49%" />
<img src="assets/readme/c-sound.svg" alt="Sound shaping, if you want it. Upsampling, DSD output, EQ, headphone profiles, crossfeed, room correction and dither." width="49%" />
<img src="assets/readme/c-layouts.svg" alt="Nine Now Playing layouts. Geek mode, VU meters, a turntable you can scratch, Cover flow, Poster and four more." width="49%" />
<img src="assets/readme/c-slsk.svg" alt="Soulseek, built in. Search, download and share from inside the player. Off until you switch it on." width="49%" />
<img src="assets/readme/c-dj.svg" alt="DJ console. Two decks, waveforms, effects and a mix recorder. Off until you turn it on." width="49%" />
</p>

<br/>

<a name="whats-new"></a>

<h3><img src="assets/readme/h-new.svg" alt="New in 1.0" width="100%" /></h3>

<table>
<tr>
<td valign="top" width="64"><img src="assets/readme/i-shelf.svg" alt="" width="44" /></td><td valign="top" width="42%"><b>Albums on a shelf</b><br/>A third view of your albums. Click a spine and it slides out with its cover, its songs and a Play button.</td>
<td valign="top" width="64"><img src="assets/readme/i-custom.svg" alt="" width="44" /></td><td valign="top" width="42%"><b>Customise the window</b><br/>Move or hide the sidebar, arrange Home, choose the buttons of the player bar and the song columns, and save layouts.</td>
</tr>
<tr>
<td valign="top" width="64"><img src="assets/readme/i-knob.svg" alt="" width="44" /></td><td valign="top" width="42%"><b>Paper and Receiver</b><br/>Paper is the new look, light by day and dark at night. Receiver has a tuning dial, needle meters and a volume knob.</td>
<td valign="top" width="64"><img src="assets/readme/i-plug.svg" alt="" width="44" /></td><td valign="top" width="42%"><b>New icon and launch</b><br/>A headphone cable that writes the letter a. At launch it plugs into a DAC that shows your own covers.</td>
</tr>
<tr>
<td valign="top" width="64"><img src="assets/readme/i-slsk.svg" alt="" width="44" /></td><td valign="top" width="42%"><b>Faster Soulseek</b><br/>Slow senders no longer hold up the list, and a download that waits moves to someone faster by itself.</td>
<td valign="top" width="64"><img src="assets/readme/i-dac.svg" alt="" width="44" /></td><td valign="top" width="42%"><b>Outputs that follow</b><br/>Change the output in Aureon or on the Mac and both agree at once, also while a song is opening.</td>
</tr>
<tr>
<td valign="top" width="64"><img src="assets/readme/i-song.svg" alt="" width="44" /></td><td valign="top" width="42%"><b>Buttons on every song</b><br/>Play next, add to the queue, add to a playlist and like, on every page.</td>
<td valign="top" width="64"><img src="assets/readme/i-queue.svg" alt="" width="44" /></td><td valign="top" width="42%"><b>A tidier queue</b><br/>Drag to reorder. The panel lines up with the page and gives the space back when it closes.</td>
</tr>
<tr>
<td valign="top" width="64"><img src="assets/readme/i-fast.svg" alt="" width="44" /></td><td valign="top" width="42%"><b>Quicker</b><br/>Large libraries open and search faster, and long download lists scroll smoothly.</td>
<td valign="top" width="64"><img src="assets/readme/i-update.svg" alt="" width="44" /></td><td valign="top" width="42%"><b>Knows about updates</b><br/>Aureon looks for a new version each time it opens. A short setup comes up once.</td>
</tr>
</table>

The full list, with every fix, is in the [release notes](RELEASE-NOTES-1.0.0.md). Older versions are on the [releases page](https://github.com/retrohog/Aureon/releases).

<br/>

<a name="screenshots"></a>

<h3><img src="assets/readme/h-screenshots.svg" alt="Screenshots" width="100%" /></h3>

<table>
<tr>
<td width="50%"><img src="Docs/images/1.0/customise.webp" alt="Home with the Customise panel open" /><br/><sub><b>Customise.</b> Every change shows at once, and Undo takes it back.</sub></td>
<td width="50%"><img src="Docs/images/1.0/receiver.webp" alt="The Receiver theme at night" /><br/><sub><b>Receiver.</b> The seek bar is a tuning dial and the volume is a knob.</sub></td>
</tr>
<tr>
<td width="50%"><img src="Docs/images/1.0/songs.webp" alt="The Songs page with the column menu open" /><br/><sub><b>Songs.</b> Pick the columns you want and drag them into order.</sub></td>
<td width="50%"><img src="Docs/images/1.0/shelf-night.webp" alt="The album shelf in Paper after dark" /><br/><sub><b>Paper at night.</b> It follows your Mac between light and dark.</sub></td>
</tr>
</table>

<sub>Pictures of the new design. Details can differ a little in the finished app.</sub>

<br/>

<a name="signal-path"></a>

<img src="assets/readme/signal-path.svg" alt="Signal path: file, decode, optional DSP, Core Audio, DAC" width="100%" />

With processing off the path is *decoder → lock-free ring buffer → DAC callback* and nothing else touches the samples. With
DSP on, the callback pulls from an `AVAudioEngine` in manual-rendering mode. The audio render thread allocates nothing,
takes no locks and sends no Swift or Objective-C messages. See [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md).

<br/>

<a name="features"></a>

<h3><img src="assets/readme/h-features.svg" alt="Features" width="100%" /></h3>

<details>
<summary><b>Playback and audio engine</b>: lossless, DSD, gapless, loudness, exclusive mode, the Lab</summary>
<br/>

<table>
<tr><td width="25%" valign="top"><b>Lossless playback</b></td><td>FLAC, ALAC, WAV, AIFF and WavPack decode to 32-bit integers. Gapless between tracks of one format; the device clock follows each track.</td></tr>
<tr><td width="25%" valign="top"><b>DSD</b></td><td>DSF and DFF play as <b>DoP</b> (bits untouched, markers continue across tracks) or convert to PCM. DSD up to 1024 decodes faster than real time.</td></tr>
<tr><td width="25%" valign="top"><b>Transitions</b></td><td>Gapless by default. Choose <b>crossfade</b> (1–12 s) or transitions that skip silence, keep existing fades and match loudness. Albums stay gapless.</td></tr>
<tr><td width="25%" valign="top"><b>Memory playback</b></td><td>Whole tracks load into RAM first, so playback does no disk reads.</td></tr>
<tr><td width="25%" valign="top"><b>Loudness</b></td><td>ReplayGain from tags, plus EBU R128 / ITU-R BS.1770-4 loudness, range, true peak and DR measured once and cached.</td></tr>
<tr><td width="25%" valign="top"><b>Multichannel</b></td><td>5.1 and 7.1 play at their own channel count when the device has the outputs, otherwise through an ITU-R BS.775 downmix.</td></tr>
<tr><td width="25%" valign="top"><b>Exclusive mode</b></td><td>Hog mode and automatic sample-rate switching per track, with an integer physical format where the device offers one.</td></tr>
<tr><td width="25%" valign="top"><b>ABX testing</b></td><td>Sample-aligned, loudness-matched, double-blind trials, scored with a p-value.</td></tr>
<tr><td width="25%" valign="top"><b>DAC profiles</b></td><td>Each output keeps its own volume limit and sound settings, and Aureon returns to a DAC when it is plugged in again.</td></tr>
<tr><td width="25%" valign="top"><b>The Lab</b></td><td>A digital loopback test that compares every sample, two DACs switched instantly with a blind test, and room correction from microphone sweeps.</td></tr>
</table>

</details>

<details>
<summary><b>Sound shaping</b>: upsampling, PCM to DSD, EQ, room correction</summary>
<br/>

<table>
<tr><td width="25%" valign="top"><b>Upsampling</b></td><td>A native polyphase sinc resampler for any rational ratio, with four oversampling filters (linear phase, minimum phase, apodizing, brickwall) that change live.</td></tr>
<tr><td width="25%" valign="top"><b>PCM → DSD</b></td><td>Turns any music into DSD64–DSD512 for a DoP DAC: your filter, half-band interpolation, then a 5th or 7th-order noise-shaping modulator. Off by default. <a href="Docs/DSD-OUTPUT.md">Details</a></td></tr>
<tr><td width="25%" valign="top"><b>EQ and correction</b></td><td>10-band parametric EQ, AutoEQ headphone profiles, BS2B crossfeed, partitioned-FFT room correction from REW impulse responses, Audio Unit plug-ins.</td></tr>
<tr><td width="25%" valign="top"><b>Dither</b></td><td>TPDF and noise-shaped dither for the last bits.</td></tr>
<tr><td width="25%" valign="top"><b>EQ comparison</b></td><td>Two EQs side by side while the music plays, matched in loudness by estimate, with a blind test.</td></tr>
</table>

</details>

<details>
<summary><b>Now Playing and interface</b>: layouts, themes, lyrics, mini player, search</summary>
<br/>

<table>
<tr><td width="25%" valign="top"><b>Shell</b></td><td>A search bar (⌘K reaches every page and main action), the output chip, the Downloads button, the mini player button and Settings across the top, and a sidebar you can edit: wide or icons, left or right, with pages, playlists, albums, artists and stations in your own order.</td></tr>
<tr><td width="25%" valign="top"><b>Customise</b></td><td>Arrange Home, the player bar, the sidebar, the top bar and the song columns, choose corners, spacing and accent, and save whole layouts.</td></tr>
<tr><td width="25%" valign="top"><b>Colours</b></td><td><b>Paper</b> is the standard look. <b>Receiver</b>, a true-black <b>AMOLED</b> and eleven more families, each with a dark and a light side. <b>Dark</b>, <b>Light</b> or <b>Auto</b>, <b>Pure black</b> for any dark side, one <b>Brightness</b> slider and any accent colour.</td></tr>
<tr><td width="25%" valign="top"><b>Backdrops</b></td><td>Flat, Soft, <b>Album</b> (colours from the playing cover) and <b>Starlight</b>.</td></tr>
<tr><td width="25%" valign="top"><b>Type</b></td><td>Figtree, bundled with its licence, in Light, Regular or Medium, with a text size from 85 % to 130 %, and Compact or Comfortable density.</td></tr>
<tr><td width="25%" valign="top"><b>Now Playing</b></td><td>Nine layouts with a preview of each in Settings: Geek mode (the default), VU meters, Cover flow, Poster, Turntable, Stage, Classic, Full-bleed and Chillax. The transport, seek bar, queue, volume and output chip stay in view at every window size.</td></tr>
<tr><td width="25%" valign="top"><b>Quality tag</b></td><td>A Hi-Res, Lossless, Lossy, DSD or Live chip on the cover, the format as a stamp, and a line of Exclusive, Signal path, Processing and Info. Hi-Res only appears for files that really are above CD quality.</td></tr>
<tr><td width="25%" valign="top"><b>Extra panels</b></td><td>Optional cards filled from your own data, at most two at a time, with a master switch and one per card.</td></tr>
<tr><td width="25%" valign="top"><b>Lyrics</b></td><td>Large, time-synced lines in every layout, from a <code>.lrc</code> file, the file's tags or LRCLIB, with their size and ±2 s timing in Settings.</td></tr>
<tr><td width="25%" valign="top"><b>Mini player</b></td><td>Four forms: a bar, a strip, a card and a menu bar popover, kept wholly on a screen and remembered for each display.</td></tr>
<tr><td width="25%" valign="top"><b>Home</b></td><td>Follows the part of the day, with quick picks and shelves chosen on your Mac from what you play.</td></tr>
<tr><td width="25%" valign="top"><b>Queue</b></td><td>Queue, History and Output tabs. Drag songs into order.</td></tr>
<tr><td width="25%" valign="top"><b>Memory</b></td><td>Reopens with your queue, song and place in it, page, window place on each display, output, theme and layout.</td></tr>
<tr><td width="25%" valign="top"><b>Search</b></td><td>Suggestions as you type, filters, a top result, recent searches and a genre grid built from your own covers.</td></tr>
</table>

</details>

<details>
<summary><b>Soulseek</b>: search, downloads, sharing</summary>
<br/>

<table>
<tr><td width="25%" valign="top"><b>Client</b></td><td>A native client written for Aureon: search, downloads with resume, uploads, browsing other users, chat rooms, private messages, friends, blocking, a wishlist and a readable protocol log.</td></tr>
<tr><td width="25%" valign="top"><b>Finds a faster sender</b></td><td>A download that waits or crawls is asked for from other people in the background, and whoever starts first sends it.</td></tr>
<tr><td width="25%" valign="top"><b>Your files stay clean</b></td><td>Downloads arrive in a hidden folder and move into place only when complete. Finished albums join your library once, unchanged, so nothing is re-tagged or rewritten.</td></tr>
<tr><td width="25%" valign="top"><b>Sharing is your choice</b></td><td>Sharing is off until you turn it on, and only the folders you tick are shared.</td></tr>
<tr><td width="25%" valign="top"><b>Out of the way of playback</b></td><td>Transfers pause if the player stalls, while casting to a network speaker, or while a DJ deck is live.</td></tr>
</table>

Soulseek is off by default (**Settings → Soulseek**). You are responsible for what you download and share; see the notice in the app and respect the rights of the artists you listen to.

</details>

<details>
<summary><b>Library and metadata</b>: tags, credits, smart playlists, hi-res check</summary>
<br/>

<table>
<tr><td width="25%" valign="top"><b>Library</b></td><td>A Core Data library with classical-aware tags (composer, work, movement, conductor, ensemble, soloists), kept current by file-system events with no rescan at start-up.</td></tr>
<tr><td width="25%" valign="top"><b>Albums</b></td><td>A shelf of coloured spines, a grid or a list, sorted and filtered by artist, year, genre, quality or date added.</td></tr>
<tr><td width="25%" valign="top"><b>Folders</b></td><td>Browse the disk as it is, with no import. Safe with symbolic links.</td></tr>
<tr><td width="25%" valign="top"><b>Tag editor</b></td><td>Atomic, bulk editing of FLAC, ALAC/AAC and MP3 tags, ReplayGain included. It never touches a file that is playing.</td></tr>
<tr><td width="25%" valign="top"><b>Search</b></td><td>A small documented query language: <code>Genre: Jazz AND Year: 1955..1965 NOT Artist: "Miles Davis"</code>.</td></tr>
<tr><td width="25%" valign="top"><b>Credits graph</b></td><td>Pick a person and see every record they worked on, in what role and with whom.</td></tr>
<tr><td width="25%" valign="top"><b>Lyrics</b></td><td>Time-synced with word highlighting, from a <code>.lrc</code> file, the file's tags or LRCLIB, with a ±2 s offset.</td></tr>
<tr><td width="25%" valign="top"><b>Duplicates</b></td><td>Finds songs and albums you have twice, recommends the best copy, and moves the rest to the Trash only after you confirm.</td></tr>
<tr><td width="25%" valign="top"><b>Deep Dive</b></td><td>Identify untagged files (AcoustID), then MusicBrainz credits, Wikipedia biographies and cover art.</td></tr>
<tr><td width="25%" valign="top"><b>Booklets</b></td><td>PDFs next to an album open in a digital booklet reader.</td></tr>
<tr><td width="25%" valign="top"><b>Playlists</b></td><td>Smart playlists filled by rules, M3U import and export, and CUE sheets.</td></tr>
<tr><td width="25%" valign="top"><b>Is it really hi-res?</b></td><td>Estimates from a file's spectrum whether it was made from a CD or a lossy file.</td></tr>
<tr><td width="25%" valign="top"><b>Best version</b></td><td>Compares the copies you own by dynamic range, loudness and real resolution.</td></tr>
<tr><td width="25%" valign="top"><b>Listening report</b></td><td>Your year in hours, artists, albums and formats, counted on your Mac.</td></tr>
<tr><td width="25%" valign="top"><b>Discogs</b></td><td>Pressings, labels and credits of the playing album, with your own token.</td></tr>
</table>

</details>

<details>
<summary><b>Outputs, rooms and casting</b>: speakers, multi-room, radio, podcasts, servers</summary>
<br/>

<table>
<tr><td width="25%" valign="top"><b>Speaker set-up</b></td><td>Several outputs at once, each with a job (stereo, left, right, centre, ambience, bass), a distance, a level and a delay. Levels follow the volume in each device's own decibel steps, and outputs are time-aligned from their reported latency.</td></tr>
<tr><td width="25%" valign="top"><b>Cast and rooms</b></td><td>The processed output as lossless FLAC to Chromecast and Nest speakers, multi-room zones across Sonos, DLNA and Chromecast, and the system AirPlay picker.</td></tr>
<tr><td width="25%" valign="top"><b>Radio and podcasts</b></td><td>Free stations worldwide, including lossless FLAC streams, optionally upsampled to the DAC's best rate. Podcasts from a directory or an RSS address: follow, like, queue and add to playlists, and they play while they download.</td></tr>
<tr><td width="25%" valign="top"><b>Cloud and servers</b></td><td>Your own Backblaze B2, S3, R2, Wasabi or MinIO bucket, Navidrome / Subsonic, Lyrion Music Server, Jellyfin and Plex.</td></tr>
<tr><td width="25%" valign="top"><b>Network DACs</b></td><td>Hands a UPnP / DLNA streamer the file itself, or a FLAC copy at the same rate and depth.</td></tr>
<tr><td width="25%" valign="top"><b>Network player</b></td><td>Aureon can appear as a UPnP / DLNA player that other apps send music to. Off by default.</td></tr>
<tr><td width="25%" valign="top"><b>Phone remote</b></td><td>A web page for any phone on your Wi-Fi, paired with a one-time code. Off by default.</td></tr>
</table>

</details>

<details>
<summary><b>DJ mode and MIDI</b>: two decks, controllers, Balanced Shuffle</summary>
<br/>

<table>
<tr><td width="25%" valign="top"><b>DJ console</b></td><td>Two decks on one mixer clock: waveforms, BPM and key (Camelot) detection, pitch and bend, SYNC, quantize, hot cues, loops, rolls, a 3-band EQ with kills, sweep filter, effects, crossfader curves, headphone cue and a WAV mix recorder. Scales to fit the window, with the library in a drawer. Off until you turn it on in Settings.</td></tr>
<tr><td width="25%" valign="top"><b>MIDI controllers</b></td><td>CoreMIDI input with MIDI Learn, 14-bit and relative encoders, soft takeover, and presets for the Pioneer DDJ-400 and Korg nanoKONTROL2.</td></tr>
<tr><td width="25%" valign="top"><b>Balanced Shuffle</b></td><td>A shuffle that follows tempo, key and energy rules, with no model involved.</td></tr>
</table>

</details>

<details>
<summary><b>Services and tools</b>: CD ripping, scrobbling, shortcuts, diagnostics</summary>
<br/>

<table>
<tr><td width="25%" valign="top"><b>Rip and convert</b></td><td>Secure CD ripping with AccurateRip and MusicBrainz; batch transcoding to AAC, Apple Lossless or FLAC.</td></tr>
<tr><td width="25%" valign="top"><b>Scrobbling and presence</b></td><td>Last.fm, ListenBrainz and Discord Rich Presence, with an offline retry queue. Secrets live in the Keychain.</td></tr>
<tr><td width="25%" valign="top"><b>Headless and remote</b></td><td><code>Aureon daemon</code> serves JSON-RPC over WebSocket with Bonjour discovery and pairing, for a companion app.</td></tr>
<tr><td width="25%" valign="top"><b>Shortcuts and keys</b></td><td>Media keys, the macOS Now Playing panel, global shortcuts, a sleep timer, and <code>aureon://</code> links for the Shortcuts app.</td></tr>
<tr><td width="25%" valign="top"><b>Diagnostics</b></td><td><code>Aureon hwdebug</code> tests exclusive mode, integer formats, rate switching and callback health on your DAC.</td></tr>
</table>

</details>

The complete list, with what each feature has been verified against, is in [Docs/FEATURES.md](Docs/FEATURES.md).

<br/>

<a name="install"></a>

<h3><img src="assets/readme/h-install.svg" alt="Install" width="100%" /></h3>

1. Download from the [latest release](https://github.com/retrohog/Aureon/releases/latest) and drag **Aureon** to **Applications**: **Aureon-1.0.0.dmg** for Apple Silicon, or **Aureon-1.0.0-universal.dmg** for Intel Macs (it runs on both). Each has a matching `.pkg` installer.
2. The app is not notarised yet. On first launch, right-click it and choose **Open**.
3. Allow access to your music folders when macOS asks.

**Build from source** (Swift 6 toolchain):

```bash
swift build -c release
./Packaging/make_installer.sh --pkg ~/Desktop     # builds Aureon.app, a dmg and a pkg (the number is in Packaging/VERSION)
```

`Aureon hwdebug` reports what your DAC accepts.

#### Which Macs

<table>
<tr><td width="25%" valign="top"><b>Apple Silicon Mac</b>, macOS 13 or later</td><td>1.0.0 (arm64 build)</td></tr>
<tr><td width="25%" valign="top"><b>Intel Mac</b>, macOS 13 or later</td><td>1.0.0 (universal build). Not yet tested on Intel hardware</td></tr>
<tr><td width="25%" valign="top"><b>Windows</b></td><td>In progress: a native Windows 11 app. No date yet</td></tr>
</table>

<br/>

<a name="known-issues"></a>

<h3><img src="assets/readme/h-issues.svg" alt="Known issues" width="100%" /></h3>

- **Casting and multi-room need time in real rooms.** If a zone crashes for you, please open an issue.
- **The app is ad-hoc signed and not notarised.** The first launch needs right-click → **Open**, and macOS can ask again for access to your music folders after an update.

### Not verified on real hardware or accounts

- **Integer mode and DoP are untested against a real USB DAC.** The built-in headphone output offers float formats only; `hwdebug` shows what your hardware accepts. DSD512 output and the MIDI presets are in the same position.
- **The privileged helper has never been registered or run as root** (it needs a signed build and your approval).
- **Casting and multi-room are verified against software speakers**, not real ones. AirPlay uses the system's route picker, so exclusive mode, rate switching and bit-perfect output do not apply.
- **Cloud storage has been run against an in-memory S3 server**, not a live account. DSD files cannot be streamed from a bucket or server.
- **CD ripping has been run against a simulated drive.** No drive-offset database is bundled.
- **Discord, Last.fm, ListenBrainz, AcoustID, MusicBrainz and artwork lookups** have been run against canned responses; you supply your own keys.
- **Jellyfin, Plex and Discogs** have been run against canned responses, not live servers or accounts.
- **The phone remote, the network player and direct streaming** have not been tried with a wide range of phones, apps and streamers.
- **The Lab tools** need a real loopback, two DACs or a microphone; their arithmetic is tested with simulated recordings.
- **WavPack and Opus** are tested with generated files.
- **The headphone cue** in DJ mode has only been run with simulated devices.

<br/>

<a name="roadmap"></a>

<h3><img src="assets/readme/h-roadmap.svg" alt="Roadmap" width="100%" /></h3>

<table>
<tr><td width="25%" valign="top"><b>Windows</b></td><td>A native Windows 11 version of the same design.</td></tr>
<tr><td width="25%" valign="top"><b>Device changes in DJ mode</b></td><td>Handle an output unplugged while the DJ mixer is using it.</td></tr>
<tr><td width="25%" valign="top"><b>Notarised releases</b></td><td>A signed, notarised app, so the first launch needs no right-click.</td></tr>
<tr><td width="25%" valign="top"><b>Mini player theme</b></td><td>A colour theme of its own for the mini player and the menu bar player.</td></tr>
<tr><td width="25%" valign="top"><b>Beat-matched transitions</b></td><td>Tempo- and key-aware transitions between queued songs, using the DJ analysis.</td></tr>
</table>

<br/>

<a name="documentation"></a>

<h3><img src="assets/readme/h-docs.svg" alt="Documentation" width="100%" /></h3>

<table>
<tr><td width="25%" valign="top"><a href="Docs/FEATURES.md">Features</a></td><td>Everything the app does, grouped by area, with a verification status for each</td></tr>
<tr><td width="25%" valign="top"><a href="Docs/ARCHITECTURE.md">Architecture</a></td><td>Pipeline, real-time rules, queue reconciliation, DSD, resampler, visualisers</td></tr>
<tr><td width="25%" valign="top"><a href="Docs/DSD-OUTPUT.md">DSD output</a></td><td>PCM→DSD design and measurements</td></tr>
<tr><td width="25%" valign="top"><a href="Docs/LIBRARY.md">Library</a></td><td>Schema, tag mapping, classical ontology</td></tr>
<tr><td width="25%" valign="top"><a href="Docs/REMOTE-PROTOCOL.md">Remote protocol</a></td><td>The daemon and the companion-app protocol</td></tr>
<tr><td width="25%" valign="top"><a href="Docs/SYSTEM-OPTIMIZATION.md">System optimisation</a></td><td>Scheduling and the privileged helper</td></tr>
</table>

<a name="contributing"></a>

<h3><img src="assets/readme/h-join.svg" alt="Contributing" width="100%" /></h3>

Found a bug, or something that does not feel right? Please [open an issue](https://github.com/retrohog/Aureon/issues) with what you did, what you expected and what happened, plus your Mac model and macOS version. Soulseek reports are especially useful, since that part is new.

Pull requests are welcome, small or large, and we will look at every one. Fork the repository, make your change on a branch, and open a pull request against `main`; see [CONTRIBUTING.md](CONTRIBUTING.md) for the build and the checks to run. Most useful right now: reports from real Intel Macs and macOS 13, a USB-DAC `hwdebug --json` report, Soulseek testing on different networks, libsoxr as an alternative resampler, and a fix for the cast encoder.

<a href="https://buymeacoffee.com/retrohog0327"><img src="assets/support.svg" alt="Enjoying Aureon? Buy me a coffee" width="100%" /></a>

### Credits and licence

Built with Swift, Core Audio and SQLite. Metadata and lyrics come from MusicBrainz, AcoustID, Wikipedia and LRCLIB.

MIT. See [LICENSE](LICENSE).
