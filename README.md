# AMCoverArt

Puts high-resolution static Apple Music cover art over the large artwork in the YouTube Music player.
Written for YouTube Music 9.36.1 on iOS 18.1.1 with roothide. It compiles, but has not been run on a device.

## Build
Install roothide Theos (https://github.com/roothide/theos), then:

    make clean package FINALPACKAGE=1

Or push this folder to a GitHub repository and run the "Build deb" workflow (untested).

## Install
1. Install the .deb with Sileo (or `dpkg -i`).
2. Make sure tweak injection is on and YouTube Music is not blacklisted in RootHide Manager.
3. Force-close YouTube Music and reopen it.

## How it works
- A new track starts a 0.35 s debounce, so skipped songs cost no requests.
- The iTunes Search API is asked in your region's store, then the US store.
- A result is used only if title, an artist, version (live, remix...) and duration (within 15 s) agree.
  Otherwise the YouTube Music art stays.
- Images are requested at 1200 px or your screen width, whichever is larger, and cached on disk (100 MB limit).
- Searches are capped at 18 per minute.
- Lock screen, Control Center, CarPlay and lists are not touched.

## If the cover does not change
Play a song in audio (Song) mode, wait 5 seconds, then open YouTube Music's Documents folder
(with Filza, for example) and read AMCoverArt-report.txt:

- `Apple Music match: no`: no safe match was found, or the request failed.
- `match: yes`, `overlay visible: no`: the artwork view differs in your build. The view tree in the
  same file shows what to target; adjust `CoverWidth()` in Tweak.x.

## Terms
Apple's Search API terms allow artwork only for promoting store content. This use falls outside them,
so keep it personal.
