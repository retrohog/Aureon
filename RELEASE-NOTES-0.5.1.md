# Aureon 0.5.1

A maintenance update: steadier casting, a more dependable Soulseek client, and a plan for when you unplug your headphones.

## New

- **Unplugging an output.** When the DAC or headphones in use disappear, Aureon moves to the system's output, keeps the queue and your place in the song, and waits on pause. Press play to go on. New outputs also show up in the list by themselves.

## Fixes

- **Multi-room and casting.** Starting or stopping a zone while music was playing could corrupt its stream. This is the likely cause of the crashes listed as a known issue in 0.5.0. A speaker that joins mid-song also always gets the start of the stream it needs.
- **Soulseek downloads that got stuck.** If the other side offered a file and then never sent it, the download held one of your three slots until you restarted. It now gives up after half a minute and tries again.
- **Soulseek uploads** no longer hold a slot when the other side stops answering, start again after a pause, and stop when you cancel them. A finished upload is no longer sometimes shown as "Connection lost".
- **Cancelled downloads stay cancelled**, even when the other side offers the file later.
- **Soulseek reconnecting.** Signing out and in quickly could leave you offline or connected twice.
- **Pausing Soulseek for more than a minute** no longer drops the transfers that were running.
- **Users who seemed unreachable.** If the server never answered a request for someone's address, Aureon did not ask again until you restarted. Now it does.
- **Very large search results** and share lists that compress well are read in full.
- **"Searching…"** goes away when the search is over.
- **Very long file names** no longer make a download fail, and a second copy of a file without an extension gets a clean name.
- **Outputs that fail to start** are released properly, so the next song can try again from a clean state.
- **Seeking from a remote.** A nonsensical position sent by a remote app could crash the player.

## Faster

- The stream encoder for casting and multi-room does far less work per block.
- Audio moves through the playback buffer in whole blocks instead of sample by sample.
- Soulseek transfers pick up at once after a pause, and checking a finished file no longer holds up the others.
- Large Soulseek share lists are built and searched much faster.

## For developers

- The project builds on GitHub again. It needs the macOS 26 SDK; the app still runs on macOS 13.
- Every build now also makes the disk images and installer packages.
- New self-tests cover the stream header, zones that change mid-stream, reconnecting, dead offers, long names and unplugged outputs.

## Known issues

- The app is not notarised yet, so the first launch needs right-click → **Open**.
- Pulling out an output while the DJ mixer is using it is not handled yet.

Apple Silicon and Intel Macs, macOS 13 or later.
