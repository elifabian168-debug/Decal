# Decal

Put any picture or live text on your Mac desktop, at any size, and make it do something when you click it.
Keep several layouts of widgets, each with its own wallpaper, and switch between them.
Everything is free; there is nothing to unlock.

## Using it

- **Open Decal** (Spotlight, or `~/Applications/Decal.app`) to show the Studio, where you create and edit widgets.
- **New widget**: New Widget makes a blank one; its arrow offers a picture file, Photos, the clipboard, and live widgets.
  You can also drop a picture into the Studio, or copy one (in a browser, Preview, a screenshot) and paste it
  with File › New Widget from Clipboard (⇧⌘V). Any picture works, including GIFs and HEIC photos.
- **Click action**: open an app, a website, a file or folder, run a Shortcut, or run a shell command.
  A widget that opens an app shows that app's icon until you give it a picture.
- **Remove Background** (Studio › Picture, the wand button while arranging, or right-click) keeps just the person,
  animal or object in a photo, as Photos does when you lift a subject. It runs on your Mac; nothing is uploaded.
  - The subject stays exactly where it was on your desktop and the widget shrinks to hug it.
  - The edge is pulled in slightly and sharpened, so no rim of the old background is left.
  - **Restore Background** puts the whole photo back, around the subject, at any time (Decal keeps the original).
  - When a photo has several subjects, **Keep only the main subject** keeps just the largest.
- **Live widgets**: Clock, Date, Countdown, Battery and Text Label are ready-made glass tiles. Any widget can show text
  (Studio › Text), on its own or over its picture, and words in braces fill themselves in and stay current:

  | Word | Shows | Word | Shows |
  | --- | --- | --- | --- |
  | `{time}` | 9:41 (follows the 12/24-hour setting) | `{date}` | November 16 |
  | `{time ampm}` | 9:41 AM | `{day}` `{month}` `{year}` | 16 · November · 2026 |
  | `{seconds}` | 07 | `{weekday}` `{weekday short}` | Monday · Mon |
  | `{greeting}` | Good morning / afternoon / evening | `{battery}` | 80% |
  | `{days until 2026-12-25}` | 39 | `{days since 2026-09-01}` | 76 |

  A line starting with `^` is drawn small, as a caption. Text fits the widget by itself, or takes a size you choose.
- **Glass** (Studio › Look › Style):
  - **Liquid Glass** looks like Apple's own widgets as your Mac shows them (System Settings › Appearance ›
    Icon & widget style). Set to Clear, it is clear glass with a light tint, a bright edge and white text; Tinted adds
    your tint color; Default and Dark are milkier.
  - **Clear Glass** is always clear. **Frosted** is a plain blur. **Picture Only** has no tile.
  - Each glass tile carries the slice of your wallpaper that is right behind it, so the glass can bend and blur
    the real wallpaper the way Apple's widgets do. With a wallpaper that changes by itself (dynamic or aerial),
    the glass shows the desktop through it instead, which looks flatter.
- **Undo** (⌘Z in the Studio, or from Decal's menu-bar menu) takes back any change to widgets: a move, a deletion,
  a new picture, a removed background.
- **Hide Widgets** (menu-bar menu, or ⇧⌘H in the Studio) clears them off the desktop until you show them again.

### Placing widgets: on the desktop

Where a widget goes and how big it is are set right on the desktop. In the Studio, **Adjust on Desktop** (or ⌘E,
the menu-bar menu, or right-click a widget) hides the other apps' windows, so you see your real desktop, and lifts every
widget onto an editing canvas, like Canva. The Studio steps aside while you arrange; when you're done, the apps come
back as they were (the app you were using in front, and apps you had hidden still hidden).

- Click a widget to select it. Shift-click adds or removes one; drag across empty space to select several.
- Drag to move (several at once if several are selected). Shift keeps a move straight.
- Corner handles resize in proportion (Shift stretches freely); side handles stretch one way. Option resizes from the center.
- The round handle below the widget rotates it. The angle eases onto every 45°; Shift moves in 15° steps.
- Magenta guides appear, and the widget snaps, when it lines up with the screen center, a screen edge, another widget,
  or one of Apple's widgets. Numbers show the distance to the nearest object on each side, and turn magenta when
  a gap equals another gap on screen. Hold ⌘ while dragging to turn snapping off.
- **Buttons over the selection** do the rest without leaving the desktop: Edit (opens the Studio on top), Style,
  Apple sizes, Rotate, Flip, Remove or Restore Background, Bring to Front, Send to Back, Duplicate, Delete.
  With several widgets selected: Align, Space Evenly, Style, Rotate and the rest.
- Click empty space to deselect, and again to finish. Done, Esc and ⌘E also finish.

The Studio's Size & Position section shows the size and offers Apple's widget sizes (Small 164 × 164, Medium
344 × 164, Large 344 × 344), Rotate, Flip and Match Picture Shape. Exact numbers are tucked under "Exact numbers".

| Keys while arranging | Does |
| --- | --- |
| Arrow keys (Shift: 10 points) | Nudge the selection |
| Delete | Delete the selection (⌘Z brings it back) |
| ⌘Z / ⇧⌘Z | Undo / Redo |
| ⌘D | Duplicate the selection |
| ⌘A | Select every widget |
| ⌘V | Paste a copied picture as a new widget, under the pointer |
| ⌘] / ⌘[ | Bring to front / Send to back |
| Esc or ⌘E | Finish |

### Layouts: groups of widgets, each with a wallpaper

A layout is a set of widgets together with the wallpaper that goes with it: "School" with your class links on one
picture, "Gaming" with game shortcuts on another. Your widgets start out in a layout called "My Desktop", paired with
the wallpaper you had.

- **Switch** from the top of the Studio's sidebar, the menu-bar menu, or the Layouts menu (⌃⌘1 to ⌃⌘9 while the
  Studio is open). The widgets change and the layout's wallpaper goes on.
- **New Layout** starts empty and keeps the wallpaper showing; **Duplicate** copies the widgets and wallpaper.
- **Name and Wallpaper…** names a layout and pairs a wallpaper with it: a picture file, a photo from Photos, one of
  Apple's colors (Choose a Color), the wallpaper showing now, or none (switching to it then leaves the wallpaper alone).
  Decal keeps its own copy of a picture you choose, so moving or deleting the original is fine.
- **Show on: All desktops / Only this desktop** (in Name and Wallpaper). A layout for "only this desktop" belongs to
  the desktop (Space) showing when you choose it. Going to that desktop puts it on, with its wallpaper; going to a
  desktop without a layout of its own brings back the layout for all desktops, and puts that layout's wallpaper on the
  desktop you arrive at, a moment after you get there (macOS keeps a wallpaper per desktop, and only lets an app set the
  wallpaper of the desktop showing). Full-screen apps are ignored. With "Displays have separate Spaces", the display
  with the pointer decides. If a desktop is deleted, its layout goes back to all desktops.
- How Decal tells desktops apart: it puts a tiny invisible window (a "mark") on each desktop it sees; a window stays on
  its desktop, and macOS says whether it's on the one showing. Decal looks a few times a second (that costs next to
  nothing). It uses no private window-server calls. (Earlier versions read the Dock's own list of desktops, in
  `com.apple.spaces`; on macOS 27 that list doesn't follow desktop switches, which is why "All desktops" stopped
  reaching other desktops.) Marks don't survive quitting Decal: after a restart, a desktop with a layout of its own is
  recognized by that layout's wallpaper, and Decal asks once only for a layout with no wallpaper of its own.
- Don't assign Decal to a desktop in the Dock (its icon shows while the Studio is open: Options › Assign To). macOS
  then puts every new Decal window on that desktop, so marks can't be made on the others: Decal shows the layout for
  all desktops there, and Only This Desktop explains this instead of working. Choose Options › Assign To › None. (Until
  0.8.1 an assignment made Decal create a new mark several times a second on any other desktop, keeping the window
  server busy: that was the CPU drain found on 2026-12-07.)
- If you choose a picture or a color in System Settings while a layout is showing, that layout keeps it.
  Apple's moving (Aerial) and dynamic wallpapers are the exception: apps can't switch to them, so a layout paired
  with one leaves the wallpaper as it is.

  For a color or a moving wallpaper, macOS tells apps only a stand-in file (Apple's default wallpaper,
  `/System/Library/CoreServices/DefaultDesktop.heic`). Decal reads what was really chosen from macOS's own wallpaper
  settings instead (read only), and never puts the stand-in on.
- Undo covers the widgets of the layout showing; switching layouts starts it afresh. Deleting a layout deletes its
  widgets for good (Decal asks first).

### Now Playing (Spotify)

A Now Playing widget (New Widget › Now Playing) shows what Spotify is playing, in any of your Spotify apps or
devices: big album art, title, artist, a progress bar with the time played and left, and back, play/pause and next
buttons. Drag along the bar (or click it) to jump through the song. Back starts the song again, or goes to the one
before in its first few seconds.

The heart at the end of the song's name puts the song in your Liked Songs (filled), or takes it out again. It's on the
widget, in the full view (where L does the same), in the widget's right-click menu and in VoiceOver's actions. Songs
only: podcast episodes, ads and your own files have no heart. The heart fills in by itself for a song that's already
liked (Decal asks Spotify when a song starts, every half minute while it plays, and when the full view opens).

Liking goes through Spotify's servers (Spotify's Mac app has no command for it): `PUT` or `DELETE /v1/me/library`
with the song's `spotify:track:` URI, and `GET /v1/me/library/contains` to read the heart, the endpoints Spotify
moved to in February 2026. They need two more permissions than the rest of Decal, `user-library-read` and
`user-library-modify`. A Spotify sign-in from before the heart doesn't have them, so the first time you press the
heart, the Spotify sign-in page opens in your browser and asks you to allow them: choose Agree, and the song is liked.
The widget keeps showing the music meanwhile. If you close that page by mistake, press the heart again.

When nothing plays, the widget keeps showing the last song, paused, looking just as it does while playing (it's kept
on disk, so it's there after a restart too); its play button starts the music again. With no song to show yet, it
shows the same player waiting ("Not playing"): its play button starts Spotify playing, and a click on it opens
Spotify. To have the widget leave the desktop while nothing plays instead (springing back in when music starts),
turn off "When nothing plays, keep showing the last song" in its Spotify settings.

Click the widget (away from its buttons) for the full view: the album art grows out of the widget, with a glow of
its colors, over a background tinted from it, with the same buttons and bar, and time-synced lyrics from LRCLIB beside
it. The line being sung lights up word by word, and each new line glides smoothly into place; sung lines stay a little
brighter than those to come. Lyrics usually time only each line, so Decal shares a line's time out among its words by
their length; lyrics that time each word are followed exactly. Click a line to jump to it. A song without lyrics gets
the art alone in the middle, bigger, with "Lyrics not available" at the top for a few seconds. Paused, the art eases
back a little. Space plays or pauses, → and ← skip, L likes the song, Esc or a click on the background closes it.
`decal://now-playing` opens the full view too (from Shortcuts, say).

Skipping is smooth: the new song's name shows the moment the Spotify app on this Mac announces it, the old art stays
until the new art has arrived and then fades into it (with the background colors and the lyrics), and Decal asks
Spotify again every half second until its servers have caught up, instead of waiting for the next regular ask.

The buttons work through the Spotify app on this Mac. If it isn't open, pressing one opens it in the background and
then does what was asked (play starts the music). The first time, macOS asks whether Decal may control Spotify:
choose Allow. Decal is signed only for this Mac, so after an update macOS may ask again. To change your answer
later: System Settings › Privacy & Security › Automation.

Decal sends each command to the running Spotify app's process rather than asking macOS for "Spotify" by name.
macOS can keep a record of a Spotify that quit before it finished starting (after an update, say), and then
anything that asks for Spotify by name waits on that record forever, until the Mac restarts. If an answer still
doesn't come within 8 seconds, the widget says "Spotify didn't answer", and the next press goes out on its own
instead of waiting behind the stuck one. Decal logs what went wrong:
`log show --last 1h --predicate 'subsystem == "dev.decal.Decal"'`.

macOS doesn't let any app draw on the lock screen (Apple marks Live Activities and lock-screen widgets unavailable on
the Mac), so this lives on the desktop, and in Decal's screen saver (below).

Setting it up once (Spotify needs the owner of the Spotify app to have Premium):

1. Open the Spotify Developer Dashboard (developer.spotify.com/dashboard) and log in with your Spotify account.
2. Create an app (any name and description) and tick **Web API**.
3. Add a redirect URI and save. Either of these, chosen to match under **Redirect URI** in Decal's Spotify section:
   - `http://127.0.0.1:43821/callback`: Decal listens on this Mac for Spotify's answer. The dashboard may call it
     "not secure" (Spotify's rules allow plain http for 127.0.0.1).
   - `decal://spotify-callback`: the browser hands the answer to Decal (it asks first; allow it). Spotify's own iOS
     guide registers this kind of address; its Web API pages don't mention it, so if the dashboard won't take it,
     use the first one.
4. Under **User Management**, add your own Spotify account's email. An app in development mode allows 5 listed users.
5. Copy the app's **Client ID** into the Now Playing widget's Spotify section in the Studio, then click
   **Sign In with Spotify** and approve in your browser.

How it behaves:
- Read only: the scopes are `user-read-currently-playing` and `user-read-playback-state`. No client secret exists
  anywhere: the sign-in uses PKCE. The sign-in is kept in the keychain (as "Decal: Spotify sign-in").
- Spotify is asked every 4 seconds while music plays (10 when paused, 15 when nothing plays), and right away when the
  Spotify app on this Mac announces a change; while it's announcing changes, three times less often (its news
  comes at once anyway). Progress moves on by itself in between. Nothing is asked while nothing can show it: no Now
  Playing widget, widgets hidden, the screens asleep or the Mac locked (unless the screen saver is showing).
- Access tokens are renewed by themselves. Spotify ends a sign-in after about six months; the widget then asks you
  to sign in again. Signing out (or changing the Client ID) forgets the sign-in.
- Podcasts show the episode and show, without lyrics. Ads show as "Advertisement". With no network the last song
  stays up, paused and marked offline, and Decal retries less and less often; when Spotify asks it to slow down,
  it waits as long as asked.
- To find lyrics Decal sends LRCLIB the song's title, artists, album and length (nothing about you), and keeps the
  lyrics it finds so each song is looked up once.

### Screen saver: Decal Now Playing

The closest a Mac gets to a lock-screen player: while your Mac is idle, a big clock, and while Spotify plays, the
album art, the song, its progress and the lyrics lighting up word by word, over the art's colors. Everything drifts
slowly so nothing sits still on the screen.

- Install it from the Studio (a Now Playing widget › Screen Saver › Install; `Scripts/build.sh --install` does it
  too), then choose it: System Settings › **Wallpaper** › **Screen Saver…** › **Decal Now Playing** (under Other).
  (Before macOS 26, System Settings had its own Screen Saver page.) If your Mac asks for the password after the
  screen saver starts (System Settings › Lock Screen), it's locked behind it.
- Decal has to be running for it to show what's playing. macOS runs screen savers inside a sandbox that can read
  files but can't sign in to Spotify, so while the screen saver shows, Decal writes what's playing (and the album art)
  to `~/Library/Application Support/Decal/ScreenSaver/`, and the screen saver reads it once a second. Nothing is
  written while it isn't showing. If Decal stops writing, it falls back to just the clock.
- macOS keeps a screen saver loaded once it has shown; a newer version takes effect the next time macOS starts it
  fresh (the install script makes that happen at once).

### Battery

Decal itself costs next to nothing while it sits on the desktop (measured at under 1% of one processor core with a
Now Playing widget showing a song). What costs more, and what it does about it:

- The full view (while open) redraws the line being sung while its words light up: 30 times a second (20 on battery
  or in Low Power Mode), and not at all once the line is lit, during pauses, or while the song is paused. It moves
  to the next line exactly when that line starts, and nothing is blurred while drawing (the background is blurred
  once per song). It adds roughly 6% of one core while open; close it when you're not watching it.
- The screen saver goes quiet the moment it's hidden (macOS doesn't always say a screen saver has ended), so it
  stops drawing and stops telling Decal to keep asking Spotify.
- Asking Spotify: see How it behaves, above.

What you can do:
- Close the full view (Esc) when you aren't looking at it, and use Hide Widgets when you don't need them.
- On battery, let the display sleep before the screen saver would start (System Settings › Lock Screen), so the screen
  saver only runs when you're plugged in. A lit display uses far more power than anything Decal draws.
- Animated GIF widgets redraw all the time while they're visible; a still picture costs nothing.
- Low Power Mode (System Settings › Battery) makes the lyrics redraw less often too.
- Activity Monitor's Energy tab shows what Decal (and "legacyScreenSaver", the screen saver's host) are using.

### More than one display

- Each widget stays on the display where you put it. To move one, right-click it › **Move to Display**, use the
  Studio's Size & Position › Display, or drag it across while arranging (it shows on the other display as it crosses).
  **Move All Widgets to Display** (menu-bar menu, or right-click) moves the whole layout, keeping each widget's place
  on the screen: one against the right edge stays against it.
- When a display goes away (unplugged, or the lid closed), its widgets wait on the main display, in the same spots
  relative to the screen. When it comes back, they go back, unless you moved them in the meantime.

### More

- **Several widgets at once**: select them on the canvas, or ⌘/Shift-click in the Studio's list, to align them,
  space them evenly, change their look, bring them to front, duplicate or delete them together.
- **Order**: widgets lower in the Studio's list sit in front of those above them. Drag rows to reorder, or use
  Bring to Front (⌘]) and Send to Back (⌘[).
- **Studio shortcuts**: ⌘N new widget, ⇧⌘V new widget from the clipboard, ⌘D duplicate, Delete removes the
  selected widgets, ⌘E arrange, ⇧⌘H hide or show widgets.
- **Right-click a widget** for Edit, Arrange, Rotate, Flip, Remove/Restore Background, Paste Picture, Center on Screen,
  Bring to Front, Send to Back, Duplicate, Delete, Undo and Hide. Drop a picture onto a widget to change it.
- On the desktop, clicks on the see-through parts of a widget (around a turned picture, outside a cut-out) go
  straight to whatever is underneath. Holding ⌘ and dragging moves a widget without arranging.

Widgets sit on the desktop, below your app windows. Set a widget's Placement to Always on Top to keep it above everything.

## Building

Needs only Apple's Command Line Tools (no Xcode). If Xcode is selected but can't be used yet (its license not
accepted), the scripts use the Command Line Tools instead.

```sh
Scripts/build.sh             # builds build/Decal.app, with the screen saver inside
Scripts/build.sh --install   # builds, copies to ~/Applications (removing the build copy), installs the screen saver, relaunches
Scripts/build-saver.sh       # builds just the screen saver (build.sh and selftest.sh use it)
Scripts/selftest.sh          # runs the automated checks (390, then 4 on the built screen saver) in a throwaway folder
Scripts/make-icon.sh         # regenerates Resources/AppIcon.icns (only if you change the icon)
Scripts/toolchain.sh         # (used by the others) picks a Swift toolchain that works on this Mac
```

The scripts call `swiftc` directly rather than `swift build`, and pin the macOS 26 SDK when only the
Command Line Tools are installed. On this Mac the newest SDK (27.0) is newer than the Swift compiler,
and the Swift package manager crashes on launch, so both defaults fail. `Package.swift` is included so the
folder opens in Xcode, but it has not been built that way.

The self-test flashes widgets, the arrange canvas and the full Now Playing view on screen for a few minutes. It never
reaches Spotify or LRCLIB: a stand-in network answers instead, the sign-in is kept in memory rather than the keychain,
and the test plays the browser's part over a real local connection. It never changes your wallpaper either:
it reads and "sets" pretend wallpapers of its own, and any Decal run with a test data folder (`DECAL_DATA_DIR`) leaves
the real wallpaper alone. A few checks ask the window server where a click would land; they are skipped while the
screen is locked, because the lock screen covers everything (and something else on screen, such as Spotlight, can
get in their way). The player's buttons go to a stand-in for the Spotify app, so the test never plays or pauses
your music, and its screen saver talks only to its own Decal (`DECAL_SAVER_TAG`). Dragging a widget across displays
is tried only while a second display is connected.

## Where things live

| What | Where |
| --- | --- |
| Layouts and their widgets | `~/Library/Application Support/Decal/layouts.json` |
| Daily backups (the last 10 days Decal was opened) | `~/Library/Application Support/Decal/Backups/` |
| The widget list from before layouts | `Backups/widgets-before-layouts.json` |
| Copies of your pictures and wallpapers | `~/Library/Application Support/Decal/Images/` |
| Settings (whether widgets are hidden, the displays seen lately) | `~/Library/Application Support/Decal/settings.json` |
| Your Spotify app's Client ID (not a secret), and the widget's settings | `~/Library/Application Support/Decal/spotify.json` |
| The last song and its art (shown while nothing plays; forgotten when you sign out) | `~/Library/Application Support/Decal/last-song.json`, `last-song-art.jpg` |
| Lyrics already found | `~/Library/Application Support/Decal/LyricsCache/` |
| The Spotify sign-in | your login keychain, as "Decal: Spotify sign-in" |
| What's playing, for the screen saver (only while it shows) | `~/Library/Application Support/Decal/ScreenSaver/` |
| Installed app | `~/Applications/Decal.app` |
| Installed screen saver | `~/Library/Screen Savers/Decal Now Playing.saver` |

To restore a backup, quit Decal and copy one of the `layouts-…` backups over `layouts.json`.
A picture copy is deleted once no layout uses it and Undo can no longer bring it back (when Decal quits); copies
nothing refers to for over a week are also cleared out.

To uninstall: quit Decal, turn off Launch at Login if you enabled it, then delete the app, that Decal folder and the
screen saver.

## Layout of the code

| File | Job |
| --- | --- |
| `Model.swift` | `Widget`, its click action, text and cut-out; `Layout` and `Wallpaper` |
| `Store.swift` | Layouts and their widgets, undo and redo, saving, backups, wallpapers, Remove Background, alignment, templates |
| `ImageLibrary.swift` | Picture copies, decoding them at the size they're shown, cutting out subjects, reading the clipboard |
| `DesktopPicture.swift` | The wallpaper drawn as macOS draws it (for glass), and the Mac's widget style |
| `Desktops.swift` | Telling desktops apart with invisible marker windows, following desktop switches, and finding a layout's desktop again after a restart (by its wallpaper, or by asking) |
| `SystemWallpaper.swift` | What System Settings really chose (a color, a moving wallpaper), and Apple's color pictures |
| `Networking.swift` | Sending web requests (replaced by a stand-in in the self-test) |
| `Spotify/` | Signing in with PKCE and the local callback (`SpotifyAuth`), the keychain (`TokenVault`), what's playing (`SpotifyClient`), the buttons (`SpotifyRemote`, Apple Events to the Spotify app) |
| `Lyrics/` | Finding lyrics on LRCLIB and keeping them (`LyricsService`) |
| `NowPlaying/` | Keeping track of what plays and the buttons (`NowPlayingCenter`), the player tile and the full view, the screen saver's copy and installing it (`SaverFeed`) |
| `Shared/` | Compiled into the app and the screen saver: the song (`Playback`), LRC with word timings, the art's colors, word-by-word lyrics (`KaraokeLyrics`), the progress bar and art, and the snapshot the two pass |
| `Sources/Saver/` | The screen saver: its view as macOS makes it, reading Decal's snapshot, and the clock-and-player screen |
| `Tests/SaverLoad/` | Loads the built screen saver bundle the way macOS does, in a fresh process |
| `Tests/Shared/` | The PASS/FAIL helpers both test programs use |
| `LiveText.swift` | Filling in live words such as `{time}`, and the battery level |
| `TextOverlayView.swift` | Drawing a widget's text, sized to fit |
| `ActionRunner.swift` | Performs a click action |
| `WidgetView.swift` | Draws a widget (picture, text, glass tile over its wallpaper slice); clicks, ⌘-drag, right-click, drops, VoiceOver |
| `WidgetWindows.swift` | One desktop window per widget, stacked in order; hiding; keeping live words and glass current; the right-click menu |
| `ArrangeCanvas.swift` | The full-screen editing canvas: selection, move, resize, rotate, keyboard, cursors, the buttons over the selection |
| `ArrangeChrome.swift` | Handle positions, and the layers that draw outlines, handles, guides and readouts |
| `SnapEngine.swift` | Pure geometry: what a dragged widget lines up with, and the guides to show |
| `Geometry.swift` | A turned rectangle, the arithmetic of dragging a handle, and which screen (or canvas) a rectangle is mostly on |
| `StudioView.swift` | The Studio window (SwiftUI): widget list, layouts, editors |
| `AppDelegate.swift` | App start-up, menu-bar item, menus, Launch at Login |

## If Apple's own desktop widgets go blank

Decal's widgets sit one layer below Apple's and don't cover them. On 2026-11-13 Apple's widgets were found
blanked (present but showing nothing) and stayed that way with Decal quit; restarting Notification Center
brought them back. The trigger was not identified. If it happens again, run this in Terminal
(Notification Center relaunches by itself):

```sh
killall NotificationCenter
```

## Known limits

- Since macOS 27, six self-test checks fail: the simulated clicks on the full view's buttons, its lyrics and
  background, and the buttons over a selected widget while arranging. The same simulated clicks work on SwiftUI
  buttons in a test window of their own, and those checks passed on macOS 26, so it may be the test or a change in
  macOS 27; real clicks there haven't been checked yet.

- Checked only by automated checks and test renders, not yet by eye or with a real mouse: the glass on the real
  desktop (in particular that the wallpaper slice lines up with the wallpaper around it), switching the real
  wallpaper (the self-test uses pretend ones), the buttons over the selection, and the Photos picker.
- Now Playing: signed in for real (2026-11-23); the buttons, the bar and the full view's controls are checked by the
  self-test against stand-ins, not yet pressed for real. The heart is checked against a stand-in for Spotify's library
  endpoints; it hasn't been pressed against the real Spotify yet. After each Decal update macOS asks once whether Decal may use
  its keychain item (Decal is signed only for this Mac, so each build looks new): choose Always Allow. The buttons
  need the Spotify app open on this Mac; whether they also steer music playing on another device (your phone) depends
  on the Spotify app passing them on.
- The screen saver has run inside macOS's own screen saver host (it told Decal it was showing, and Decal kept it up
  to date); how it looked there hasn't been checked by eye. Moving widgets between displays is checked with pretend displays; dragging across real displays only runs
  while a second one is connected.
- macOS keeps a wallpaper per desktop (Space) unless "Show on all Spaces" is on; a layout sets the wallpaper of the
  desktop you are on.
- Remove Background needs macOS 14 or later, and works on still pictures (not GIFs). GIFs can't be flipped either.
- Several selected widgets move together, and the Rotate buttons turn each of them, but they don't resize together;
  resize them one at a time.
- A selection that spans two displays moves only the widgets on the display you drag on.
- While arranging, widgets are shown without their drop shadows, and a widget dragged to another display clips at
  the screen edge until you let go.
- The app is signed only for this Mac. Sharing it with other people would need an Apple Developer ID and notarization.
- Launch at Login uses the system login-items service; a school- or work-managed Mac may block it.
- Widget positions are saved per screen coordinate. A widget left on a monitor you unplug moves to the main screen.
