<div align="center">

<img src="assets/banner.svg" alt="Aureon: bit-perfect music, from file to your DAC" width="100%" />

<br/><br/>

<a href="https://github.com/retrohog/Aureon/releases/latest"><img src="assets/readme/btn-download.svg" alt="Download for Mac" height="48" /></a>&nbsp;
<a href="Docs/releases/1.0.0.md"><img src="assets/readme/btn-new.svg" alt="What's new in 1.0" height="48" /></a>&nbsp;
<a href="https://buymeacoffee.com/retrohog0327"><img src="assets/readme/btn-coffee.svg" alt="Buy me a coffee" height="48" /></a>

<br/><br/>

<img src="assets/readme/page-1-path.svg" alt="Nothing touches your music. Every file plays at its own rate and depth, straight to your DAC: file, decode, Core Audio in exclusive mode." width="100%" align="top" /><img src="assets/readme/page-2-shelf.svg" alt="Albums, on a shelf. Each one is a coloured spine. Pull it out for the cover and the songs." width="100%" align="top" /><img src="assets/readme/page-3-receiver.svg" alt="Or a hi-fi. The Receiver theme: tune through a song, turn the volume, watch the needles." width="100%" align="top" /><img src="assets/readme/page-4-yours.svg" alt="Move it all. Sidebar, Home, player bar, song columns and colours. Save it as a layout." width="100%" align="top" /><img src="assets/readme/page-5-more.svg" alt="Nine Now Playing layouts, Soulseek built in, and a DJ console with two decks." width="100%" align="top" /><img src="assets/readme/page-6-notch.svg" alt="Lives in the notch, with a glow in the colours of the cover. Sing along with the voice taken out. Your year in music as a cable. Playlist import from Spotify, Apple Music, CSV or M3U, and a card when there is a new version." width="100%" align="top" /><img src="assets/readme/page-7-plug.svg" alt="Plug in. Free, open source, for any Mac on macOS 13 or later." width="100%" align="top" />

</div>

<br/>

**Aureon is a native macOS music player that does not touch your files on the way to the DAC.** Tracks are decoded at
their own sample rate and bit depth into 32-bit integers, a lock-free ring buffer feeds the DAC callback, and the
signal-path view shows every stage in the chain. Upsampling, EQ, crossfeed, room correction and DSD are there when you
switch them on; when they are off they are out of the path, not set to neutral.

<a name="whats-new"></a>

## New in 1.0

- **Paper**, a new look for day and night, and a new icon
- **Album shelf**, the Receiver theme and a window you can arrange
- **Faster Soulseek** that moves a slow download to someone else by itself
- **Outputs** that change with the Mac, in both directions
- **Play next, queue, playlist and like** on every song
- **Karaoke**, with the voice taken out or left on its own
- **Your year in music**, drawn as a cable you can save as a picture
- **Playlist import** from a Spotify or Apple Music link (a Spotify playlist link gives its first 100 songs), a file (Spotify, Apple Music, CSV, M3U) or a pasted list
- **Notch player** around the MacBook's notch, with a soft glow; switch it off in Settings, Mini player
- **Update card** when a newer version is out

[Everything in 1.0](Docs/releases/1.0.0.md). Older versions are on the [releases page](https://github.com/retrohog/Aureon/releases).

<a name="install"></a>

## Install

1. Download from the [latest release](https://github.com/retrohog/Aureon/releases/latest): **Aureon-1.0.0.dmg** for Apple Silicon, **Aureon-1.0.0-universal.dmg** for Intel Macs.
2. Drag **Aureon** to **Applications**. The first time, double-click it and close the warning. On macOS 15 (Sequoia) or later, open **System Settings > Privacy & Security**, scroll down, press **Open Anyway** beside the message about Aureon, and confirm. On macOS 13 and 14, right-click it and choose **Open** instead. The app is not notarised yet.
3. Allow access to your music folders when macOS asks.

<a name="features"></a>

## The details

<details>
<summary><b>Playback and audio engine</b>: lossless, DSD, gapless, loudness, exclusive mode, the Lab</summary>
<br/>

<table>
<tr><td width="25%" valign="top"><b>Lossless playback</b></td><td>FLAC, ALAC, WAV, AIFF and WavPack decode to 32-bit integers. Gapless between tracks of one format; the device clock follows each track. MP3 and AAC play too, marked as lossy.</td></tr>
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
<tr><td width="25%" valign="top"><b>Customise</b></td><td>Arrange Home, the player bar (including the hi-fi front panel), the sidebar, the top bar and the song columns, choose corners, spacing and accent, and save whole layouts.</td></tr>
<tr><td width="25%" valign="top"><b>Colours</b></td><td><b>Paper</b> is the standard look. <b>Receiver</b>, a true-black <b>AMOLED</b> and eleven more families, each with a dark and a light side. <b>Dark</b>, <b>Light</b> or <b>Auto</b>, <b>Pure black</b> for any dark side, one <b>Brightness</b> slider and any accent colour.</td></tr>
<tr><td width="25%" valign="top"><b>Backdrops</b></td><td>Flat, Soft, <b>Album</b> (colours from the playing cover) and <b>Starlight</b>.</td></tr>
<tr><td width="25%" valign="top"><b>Type</b></td><td>Figtree, bundled with its licence, in Light, Regular or Medium, with a text size from 85 % to 130 %, and Compact or Comfortable density.</td></tr>
<tr><td width="25%" valign="top"><b>Now Playing</b></td><td>Nine layouts with a preview of each in Settings: Geek mode (the default), VU meters, Cover flow, Poster, Turntable, Stage, Classic, Full-bleed and Chillax. The transport, seek bar, queue, volume and output chip stay in view at every window size.</td></tr>
<tr><td width="25%" valign="top"><b>Quality tag</b></td><td>A Hi-Res, Lossless, Lossy, DSD or Live chip on the cover, the format as a stamp, and a line of Exclusive, Signal path, Processing and Info. Hi-Res only appears for files that really are above CD quality.</td></tr>
<tr><td width="25%" valign="top"><b>Extra panels</b></td><td>Optional cards filled from your own data, at most two at a time, with a master switch and one per card.</td></tr>
<tr><td width="25%" valign="top"><b>Lyrics</b></td><td>Large, time-synced lines in every layout, from a <code>.lrc</code> file, the file's tags or LRCLIB, with their size and ±2 s timing in Settings.</td></tr>
<tr><td width="25%" valign="top"><b>Karaoke</b></td><td>Large words over the colours of the cover, filling as they are sung, in a view that can fill the window. Pull a cable to take the voice out or leave only the voice, on stereo songs at 44.1 or 48 kHz (not DSD, hi-res or surround files).</td></tr>
<tr><td width="25%" valign="top"><b>Mini player</b></td><td>Four forms: a bar, a strip, a card and a menu bar popover, kept wholly on a screen and remembered for each display. The notch player is set up on the same Settings page.</td></tr>
<tr><td width="25%" valign="top"><b>Notch player</b></td><td>The song around the notch at the top of the screen, opening to the cover, lyric line, seek bar and controls under the pointer; a small pill on a screen without a notch. A glow along its lower edge (Edge light, Song line or Halo) follows the bass, in the colours of the cover, orange or white. On by default; switch it off in <b>Settings → Mini player</b>.</td></tr>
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
<tr><td width="25%" valign="top"><b>Client</b></td><td>A native client written for Aureon: search, downloads with resume, uploads, browsing other users, chat rooms, private messages, friends, blocking, a wishlist and a readable protocol log. A search stops at 100 files; press <b>Load 100 more</b> to go on.</td></tr>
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
<tr><td width="25%" valign="top"><b>Playlists</b></td><td>Smart playlists filled by rules, import from a Spotify or Apple Music link (the first 100 songs of a Spotify playlist; copy the songs in its desktop app for the rest), a Spotify, Apple Music, CSV or M3U file or a pasted list, M3U export, and CUE sheets.</td></tr>
<tr><td width="25%" valign="top"><b>Is it really hi-res?</b></td><td>Estimates from a file's spectrum whether it was made from a CD or a lossy file.</td></tr>
<tr><td width="25%" valign="top"><b>Best version</b></td><td>Compares the copies you own by dynamic range, loudness and real resolution.</td></tr>
<tr><td width="25%" valign="top"><b>Listening report</b></td><td>Your year in hours, artists, albums and formats, counted on your Mac.</td></tr>
<tr><td width="25%" valign="top"><b>Your year in music</b></td><td>The year as a cable that rises in the months you listened most, with a few covers and the stories that stand out, saved as a picture if you like. Open it from the report, with ⌘K, or from Home in December and January once there is enough to tell.</td></tr>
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
<tr><td width="25%" valign="top"><b>Update card</b></td><td>When a newer version is out, a card offers Download, See what's new, Skip this version or Later. Aureon does not install it by itself.</td></tr>
<tr><td width="25%" valign="top"><b>Headless and remote</b></td><td><code>Aureon daemon</code> serves JSON-RPC over WebSocket with Bonjour discovery and pairing, for a companion app.</td></tr>
<tr><td width="25%" valign="top"><b>Shortcuts and keys</b></td><td>Media keys, the macOS Now Playing panel, global shortcuts, a sleep timer, and <code>aureon://</code> links for the Shortcuts app.</td></tr>
<tr><td width="25%" valign="top"><b>Diagnostics</b></td><td><code>Aureon hwdebug</code> tests exclusive mode, integer formats, rate switching and callback health on your DAC.</td></tr>
</table>

</details>

<a name="signal-path"></a>

<details>
<summary><b>Signal path</b></summary>
<br/>

With processing off the path is *decoder → lock-free ring buffer → DAC callback* and nothing else touches the samples. With
DSP on, the callback pulls from an `AVAudioEngine` in manual-rendering mode. The audio render thread allocates nothing,
takes no locks and sends no Swift or Objective-C messages. See [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md).

</details>

<a name="known-issues"></a>

<details>
<summary><b>Known issues, and what is not verified yet</b></summary>
<br/>

- **Casting and multi-room need time in real rooms.** If a zone crashes for you, please open an issue.
- **The app is ad-hoc signed and not notarised.** The first launch needs **Open Anyway** in **System Settings > Privacy & Security** on macOS 15 or later (see [Install](#install)); on macOS 13 and 14, right-click → **Open** works. macOS can ask again for access to your music folders after an update.
- **Playlist import from a link** reads the services' public pages and can stop working when they change them.

#### Not verified on real hardware or accounts

- **Karaoke, your year in music, playlist import, the notch player and the update card** have been run on an Apple Silicon Mac only, not on an Intel Mac or on macOS 13.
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

</details>

<a name="roadmap"></a>

<details>
<summary><b>Roadmap</b></summary>
<br/>

<table>
<tr><td width="25%" valign="top"><b>Windows</b></td><td>A native Windows 11 version of the same design.</td></tr>
<tr><td width="25%" valign="top"><b>Device changes in DJ mode</b></td><td>Handle an output unplugged while the DJ mixer is using it.</td></tr>
<tr><td width="25%" valign="top"><b>Notarised releases</b></td><td>A signed, notarised app, so the first launch needs no extra steps in Privacy & Security.</td></tr>
<tr><td width="25%" valign="top"><b>Mini player theme</b></td><td>A colour theme of its own for the mini player and the menu bar player.</td></tr>
<tr><td width="25%" valign="top"><b>Beat-matched transitions</b></td><td>Tempo- and key-aware transitions between queued songs, using the DJ analysis.</td></tr>
</table>

</details>

<details>
<summary><b>Which Macs, and building from source</b></summary>
<br/>

<table>
<tr><td width="25%" valign="top"><b>Apple Silicon Mac</b>, macOS 13 or later</td><td>1.0.0 (arm64 build)</td></tr>
<tr><td width="25%" valign="top"><b>Intel Mac</b>, macOS 13 or later</td><td>1.0.0 (universal build). Not yet tested on Intel hardware</td></tr>
<tr><td width="25%" valign="top"><b>Windows</b></td><td>In progress: a native Windows 11 app. No date yet</td></tr>
</table>

**Build from source** (Swift 6 toolchain):

```bash
swift build -c release
./Packaging/make_installer.sh --pkg ~/Desktop     # builds Aureon.app, a dmg and a pkg (the number is in Packaging/VERSION)
```

`Aureon hwdebug` reports what your DAC accepts.

</details>

<a name="documentation"></a>

<details>
<summary><b>Documentation</b></summary>
<br/>

<table>
<tr><td width="25%" valign="top"><a href="Docs/FEATURES.md">Features</a></td><td>Everything the app does, grouped by area, with a verification status for each</td></tr>
<tr><td width="25%" valign="top"><a href="Docs/ARCHITECTURE.md">Architecture</a></td><td>Pipeline, real-time rules, queue reconciliation, DSD, resampler, visualisers</td></tr>
<tr><td width="25%" valign="top"><a href="Docs/DSD-OUTPUT.md">DSD output</a></td><td>PCM→DSD design and measurements</td></tr>
<tr><td width="25%" valign="top"><a href="Docs/LIBRARY.md">Library</a></td><td>Schema, tag mapping, classical ontology</td></tr>
<tr><td width="25%" valign="top"><a href="Docs/REMOTE-PROTOCOL.md">Remote protocol</a></td><td>The daemon and the companion-app protocol</td></tr>
<tr><td width="25%" valign="top"><a href="Docs/SYSTEM-OPTIMIZATION.md">System optimisation</a></td><td>Scheduling and the privileged helper</td></tr>
</table>

</details>

The complete feature list, with what each one has been verified against, is in [Docs/FEATURES.md](Docs/FEATURES.md). The app pictures on this page are drawings of the design; details can differ a little in the finished app.

<a name="contributing"></a>

## Contributing

Found a bug, or something that does not feel right? Please [open an issue](https://github.com/retrohog/Aureon/issues) with what you did, what you expected and what happened, plus your Mac model and macOS version. Soulseek reports are especially useful, since that part is new.

Pull requests are welcome, small or large, and we will look at every one. Fork the repository, make your change on a branch, and open a pull request against `main`; see [CONTRIBUTING.md](CONTRIBUTING.md) for the build and the checks to run. Most useful right now: reports from real Intel Macs and macOS 13, a USB-DAC `hwdebug --json` report, Soulseek testing on different networks, libsoxr as an alternative resampler, and a fix for the cast encoder.

<a href="https://buymeacoffee.com/retrohog0327"><img src="assets/support.svg" alt="Enjoying Aureon? Buy me a coffee" width="100%" /></a>

### Credits and licence

Built with Swift, Core Audio and SQLite. Metadata and lyrics come from MusicBrainz, AcoustID, Wikipedia and LRCLIB.

MIT. See [LICENSE](LICENSE).
