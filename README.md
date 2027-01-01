# AMCoverArt

Puts high-resolution static Apple Music cover art over the large artwork in the YouTube Music player,
the large cover on album pages, and the lock screen.
Written for YouTube Music 9.36.1 on iOS 18.1.1 with roothide. It compiles, but has not been run on a device.

## Build
Install roothide Theos (https://github.com/roothide/theos), then:

    make clean package FINALPACKAGE=1

Or push this folder to a GitHub repository and run the "Build deb" workflow (untested).

## Install
1. Install the .deb with Sileo (or `dpkg -i`).
2. Make sure tweak injection is on and YouTube Music is not blacklisted in RootHide Manager.
3. Force-close YouTube Music and reopen it.

## Settings
Settings app > AMCoverArt (needs PreferenceLoader): Enabled and Logging, both on by default
(force-close YouTube Music after changing either).

## Cache
Covers not shown for 36 hours are deleted (checked at launch and when a new cover is saved), as are the oldest once the cache passes 100 MB or 400 covers.

## Enlarge bug
YouTube Music can leave its player at the fullscreen size after the enlarged view is closed.
The tweak puts it back.

## How it works
- YouTube's images and views are left as they are; only the pixels drawn for large covers are swapped.
- The lock screen gets the same cover by replacing the artwork in the now-playing info. Wide video
  thumbnails are left alone.
- For an unknown cover, the iTunes API and the music.apple.com search page are searched. The page is
  not a supported API and can change without notice.
- Candidates must agree on title, artist, version and (songs) duration. Their thumbnails are then
  compared with YouTube's cover, and the closest is used only if it is close enough.
- Each pair is saved (up to 400), so a known cover is swapped before it is drawn.

## If a cover does not change
Turn Logging on, then take a screenshot while the problem is visible: the on-screen layout is added to the log.
Read AMCoverArt-log.txt in YouTube Music's Documents folder. `closest differs by` above 22 means no
Apple Music cover looked like YouTube's; `header not understood` lists what was read on an album page.

## Terms
Apple's Search API terms allow artwork only for promoting store content. This use falls outside them,
so keep it personal.
