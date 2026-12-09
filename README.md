# Streamlet

Your music streaming service as a small Mac app with a player in the menu bar.

Streamlet opens the web player of a streaming service (SoundCloud, Spotify,
YouTube Music, Deezer, Apple Music, Tidal, Bandcamp or any other URL) in its own
window. The menu bar shows the current track, and you can play, pause, skip and
seek from there without the window. Close the window and the music keeps playing.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/fgnass/streamlet/main/install.sh | sh
```

Or download `Streamlet.zip` from the [latest release](https://github.com/fgnass/streamlet/releases/latest).
Requires macOS 13 or later on Apple silicon. On an Intel Mac, [build it yourself](#build).

The app is not notarized. A download with `curl` gets no quarantine flag, so
macOS opens it without a warning. If you download the zip with a browser,
macOS blocks the first start: open System Settings → Privacy & Security and
click Open Anyway.

## How it works

Streamlet shows the service's own web page in WebKit, the engine of Safari.
A script in the page reads the track and the playback state from the
[Media Session API](https://developer.mozilla.org/docs/Web/API/Media_Session_API)
and from the page's audio and video elements. The menu bar controls send their
commands back to the page through the same API.

What this means for you:

- A service that does not play in Safari does not play in Streamlet.
- Next, previous and seek work only when the service supports them in the
  Media Session API. Play and pause also work without it.
- Shuffle and repeat appear only for services where Streamlet knows the
  buttons in the web player. At the moment this is SoundCloud.

## Cast to a speaker

Streamlet can send its audio to a Google Cast device, for example a Chromecast Audio
or a Nest speaker. Click the speaker button in the player, or right-click the menu bar
item → Cast To, and select a device. The first time, macOS asks for access to the local
network and for permission to record Streamlet's audio.

While Streamlet casts, the Mac's speakers stay silent. Streamlet records only its own
audio (with a Core Audio process tap) and sends it as an uncompressed stream on your
local network. The device plays it about one to three seconds later. This works with
every service, but needs macOS 14.2 or later.

## Privacy

You sign in to the service in Streamlet's window. Cookies and website data stay
in Streamlet's WebKit data store on your Mac. Streamlet sends no data to anyone
other than the services you open and the cast device you select. To show the
service suggestions, it loads their icons once from the services' websites.

When you import tracks from a page (menu bar item → right-click → Import Tracks…),
Streamlet loads that page in a hidden web view. When the page embeds or links
players of YouTube, Spotify, Bandcamp or Deezer, Streamlet asks these services
for the artists and titles of their tracks (youtube.com, open.spotify.com,
bandcamp.com, api.deezer.com), without cookies. To find the tracks in the open
service, it sends their artists and titles to that service, for example to
api.deezer.com. On youtube.com, it asks music.youtube.com from the open page,
because youtube.com cannot search for songs and albums. It does this already while
it shows the tracks of a page, before you add them. Then it adds them to the queue of the service's player in the open
page. To show which tracks are there already, Streamlet reads the track ids of the
queue from the open page, while the import window is open. "Clear Queue" (Deezer and
Spotify) empties the queue in the open page; the current track keeps playing.
"Read with AI" reads a page again with the language model of macOS (Apple
Intelligence). The model runs on your Mac: the text of the page goes nowhere else. To show which services you are signed in to, Streamlet looks at the
names of the sign-in cookies in its own web data (for example `arl` for Deezer). It
never reads their values. Pages that you save as sources are read again in the
hidden web view when you open the import window and their last reading is older
than 30 minutes, never in the background. Streamlet also loads the icons of these
sites from the sites themselves. The import window shows the
covers of the found tracks from the image servers of that service (for example
cdn-images.dzcdn.net, i.scdn.co or googleusercontent.com). The imported tracks
and the search results stay in `~/Library/Application Support/Streamlet`.

When you open the concerts window (menu bar item → right-click → Concerts…),
Streamlet reads the concert sources in a hidden web view: the concert calendar of Byte FM
(byte.fm), and the pages that you add under Sources, for example the programmes of venues.
Byte FM gives the cities to choose from. Later, it reads a source when the window opens,
or when Streamlet starts and you chose a city, and the last reading of the source is older
than 12 hours. When a page has schema.org data about its events, Streamlet
takes the concerts from it. Else the language model of Apple Intelligence reads the text of
the page on your Mac; the text goes nowhere. It compares the artist of the track that plays
with these concerts on your Mac. The concerts stay in `~/Library/Application Support/Streamlet`.
Before you open the concerts window once, Streamlet reads no concerts. When you are signed in
to Deezer or Spotify, Streamlet also reads your favorite songs and artists once a day, to
show which concerts you can like: from deezer.com, and from open.spotify.com with the queries
of Spotify's web player (in the open player, or else in a hidden page). The liked songs count
most. To find the artists
of the concerts in your city, their related artists, their most played tracks and their
genres, it sends their names to api.deezer.com, without cookies. Their pictures come from
cdn-images.dzcdn.net. A click on play puts these tracks into the player in the open page:
in Deezer after the track that plays now, in Spotify after the tracks that you queued (Spotify
searches the tracks by the name of the artist). Your favorites go nowhere: Streamlet compares
them on your Mac and keeps them in the same folder.

To sign out of all services: menu bar item → right-click → Clear Website Data….

## Build

```sh
./build.sh           # build/Streamlet.app
./build.sh install   # also copy to ~/Applications
./build.sh release   # also write build/Streamlet.zip for a GitHub release
./run.sh             # debug build, without an app bundle
```

Requires the Xcode Command Line Tools (Swift 5.9 or later). `build.sh` builds for the
Mac it runs on, so this also works on an Intel Mac. Only `release` always builds for
Apple silicon. To build for another architecture, set `STREAMLET_ARCH` (`arm64` or `x86_64`).

Signing: set `STREAMLET_SIGN_IDENTITY` to sign with a given identity, for
example a Developer ID. Otherwise `build.sh` uses a certificate named
"Streamlet Local Signing" if one is in the keychain, else ad hoc.

"Open at Startup" uses a login item and works only in the app bundle, not with
`run.sh`.

## Releases

Releases are made by [release-please](https://github.com/googleapis/release-please)
from the commit messages: `fix:` makes a patch release, `feat:` a minor release.
After each push to `main`, a GitHub Action keeps a release pull request up to date
with the next version and the changelog. Merge it to publish the release. A second
job then builds the app on macOS and attaches `Streamlet.zip` to it.

To be reminded of unreleased changes when you push, turn on the hook in `.githooks`
once per clone: `git config core.hooksPath .githooks`

## Contributing

Issues and pull requests are welcome. To add shuffle, repeat or like for a
service, add an entry to `serviceControls` in
`Streamlet/Sources/MediaSessionBridge.swift`: a selector for the button in the
service's web player and a function that reads its state. Test it with the
real service before you open a pull request.

## License

MIT, see [LICENSE](LICENSE). Third-party packages keep their own licenses, see
[THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
