# Kindle Screen

Turns a jailbroken **Kindle Paperwhite** into a **wireless second screen for a Mac**, over Wi-Fi. The Mac sees an
extra display called "Kindle". Drag windows onto it, and the Kindle shows them in e-ink: docs and PDFs, a terminal,
chat, notes, articles.

**Status (5 Dec 2026): working and in daily use.**
- Tested on a Kindle Paperwhite 3 (7th gen, firmware 5.16.2.1.1, jailbroken with WinterBreak) and a MacBook on
  macOS 26.7.
- Portrait and landscape, 3 text sizes, 3 contrast levels.
- The Kindle finds the Mac on the network by itself.
- The Mac app starts at login and only adds the "Kindle" display while a Kindle is actually showing it.
- Typing shows up in about half a second. That's close to what e-ink allows: a single refresh of the panel takes
  about 0.3 s.

## How it works

```
 Mac (menu-bar app)                                             Kindle (jailbroken)
 ─────────────────                                              ───────────────────
 virtual display "Kindle" ── ScreenCaptureKit, ≤20 fps          receiver.sh
   → 16 grey levels (contrast curve)                              asks the Mac for the next change
   → only the rectangle that changed, as a PNG   ◀── Wi-Fi ───   (long-poll, outgoing only)
   → HTTP server on port 8766, token-protected   ── PNG ───▶     draws it with FBInk (GL16;
                                                                  full flashing GC16 refresh now and then)
```

- **Mac side** (`mac/`, Swift, no dependencies): a menu-bar app.
  - Creates the extra display with macOS's `CGVirtualDisplay`. That is a private (undocumented) API, so a future
    macOS update could break it.
  - Captures the display with ScreenCaptureKit and keeps it in greyscale.
  - Works out which part of the screen changed and serves just that part. It decides when to send it, and when a
    full clean refresh is due to clear e-ink ghosting.
- **Kindle side** (`kindle/`, shell): a script started from the Kindle's Library.
  - Pauses the Kindle's own interface (home screen, status bar) so it can't draw over the picture.
  - Keeps asking the Mac for updates and draws them.
  - Gives the Kindle back when you press the power button, choose "Disconnect Kindle" on the Mac, or the Mac
    goes away. The power button is read straight from the Kindle's input device: while screen mode keeps the Kindle
    awake, its power manager ignores the button and tells no one.
  - Just after waking, the Kindle can take a minute or two before it can reach the Mac, even though its internet
    works sooner. So the receiver leaves the Kindle's own screen alone until the Mac answers, tries gently every
    few seconds (no bursts: firing connections at the whole network made it far worse), and waits up to 5 minutes.
  - The Kindle's firewall blocks incoming connections, so the Kindle always connects to the Mac, never the other way
    round.

### Keeping the Mac safe

An extra display that the Kindle isn't showing would be an invisible screen on the Mac: windows, dialogs and System
Settings could open on it where you can't see them. This happened once during development. So the app:
- only creates the display while a Kindle is connected, and only once it has Screen Recording permission;
- removes it as soon as the Kindle says goodbye (power button), about 25 s after the Kindle stops asking for updates
  otherwise, when capture fails, and when the app quits;
- "Disconnect Kindle" keeps telling the Kindle to stop at each request until it does, and the display isn't
  added again meanwhile;
- never adds, arranges or removes the display while the Mac's own screen is off or locked, nor in the first 3 s
  after it comes back. A removal asked for meanwhile waits until the Mac is unlocked. (On 5 Dec 2026 the Mac
  restarted after the display was added just before its screen went to sleep and removed while it was locked.)
- keeps the Mac awake while a Kindle is connected, as screen-sharing apps do (a power assertion, visible in
  `pmset -g assertions`). It is released when the Kindle disconnects or the app quits; no setting is changed. On
  battery a MacBook otherwise turns its screen off after a couple of idle minutes and then sleeps, and a sleeping
  Mac can't be reached by the Kindle;
- makes every display change for the current session only (`.forSession`), never permanently;
- always places it beside the built-in screen. macOS mirrors new displays by default; the app undoes that.

## Repository layout

| Path | What |
|---|---|
| `mac/Sources/` | The Mac app: virtual display, capture, frame diffing and refresh choices, HTTP server, menu |
| `mac/build.sh` | Builds and signs `Kindle Screen.app` and installs it in /Applications (`--no-install` to only build) |
| `mac/make-signing-cert.sh` | One-time: creates the local code-signing certificate `build.sh` signs with |
| `mac/probe/`, `mac/tools/` | Small tools used while developing (list display modes, set a white wallpaper) |
| `kindle/macscreen/receiver.sh` | The Kindle side: finds the Mac, pauses the Kindle's interface, draws updates |
| `kindle/documents/*.sh` | Items in the Kindle's Library: **Mac Screen - Start** and **Mac Screen - Dev Link** |
| `kindle/install.sh` | Copies the Kindle side onto a Kindle plugged in by USB and writes its settings |
| `dev/` | Dev link: run shell commands on the Kindle from the Mac over Wi-Fi (`kctl.py`), grab its screen (`kshot.py`) |

## Setting it up

### 1. Jailbreak the Kindle

Use [WinterBreak](https://kindlemodding.org/jailbreaking/WinterBreak/) (firmware below 5.16.4; newer firmware needs a
different method). Take a full copy of the Kindle's USB drive first. The jailbreak puts
[FBInk](https://github.com/NiLuJe/FBInk) at `/var/local/kmc/bin/fbink`, which `receiver.sh` uses to draw, and lets
the Kindle run `.sh` files from its Library. Then
[stop automatic updates](https://kindlemodding.org/jailbreaking/prevent-auto-update/): an Amazon update can remove
the jailbreak.

### 2. Build the Mac app

Needs macOS 14 or later and the Xcode Command Line Tools (`xcode-select --install`).

```sh
mac/make-signing-cert.sh   # once per Mac
mac/build.sh               # builds, signs, installs /Applications/Kindle Screen.app
open "/Applications/Kindle Screen.app"
```

- **Why the certificate:** macOS ties the Screen Recording permission to the app's signature. Without a stable
  signature, every rebuild counts as a new app and loses the permission. The certificate is self-signed, stays in
  this Mac's login keychain and is only used for this app.
- **Screen Recording permission:** click the ▯ icon in the menu bar → **Allow Screen Recording…**. If "Kindle
  Screen" isn't in the list in System Settings, drag it in from /Applications, switch it on, and reopen the app.
- The app adds itself to **Login Items** on first launch. Turn this off with ▯ → **Start at Login**.

### 3. Put the Kindle side on the Kindle

Plug the Kindle into the Mac by USB, then:

```sh
kindle/install.sh
```

This copies the scripts and writes two settings files on the Kindle: `screen.conf` (the Mac's address and the app's
connection token) and `devlink.conf` (the same for the dev link). The tokens are read from this Mac and never go into
git. Eject and unplug the Kindle.

## Everyday use

1. On the Kindle, tap **Mac Screen - Start** in the Library. The Kindle must be on the same Wi-Fi as the Mac.
2. On the Mac, click a window, then **Window → Move to "Kindle"**. Make it fill the Kindle with **fn ⌃ F** (or
   **Window → Move & Resize → Fill**), or drag a window off the right edge of the screen.
3. To stop, press the Kindle's **power button**, or ▯ → **Disconnect Kindle** (⌘D). Tap **Start** on the Kindle to
   connect again. Don't use **Quit Kindle Screen** for this: it closes the app, and nothing can connect until you
   open it again.

Tips:
- Charge the Kindle from a wall or phone charger. **Plugged into the Mac, it switches to USB-drive mode and drops
  Wi-Fi.**
- Dark text on a light background looks far better and updates faster on e-ink than light-on-dark themes.
- Avoid touching the Kindle's screen while it's showing the Mac: touches aren't used, but the paused Kindle interface
  may act on them when it comes back.

### Menu (▯ in the menu bar)

| Item | What |
|---|---|
| **Disconnect Kindle** (⌘D) | Gives the Kindle back its own screen; the app keeps running |
| **Clean Refresh** (⌘R) | One full flashing refresh to clear ghosting |
| **Orientation** | Portrait, or landscape with the power button on the left or right |
| **Text Size** | Large, Medium, or Small (more space) |
| **Contrast** | How hard greys are pushed towards black and white |
| **Start at Login** | On by default |

### Fine-tuning

`~/Library/Application Support/KindleScreen/tuning.json` is read again whenever it changes, with no restart needed:

| Key | Default | Meaning |
|---|---|---|
| `minInterval` | 0.1 | Seconds between updates, at least |
| `settle` | 0.04 | Wait for this much quiet before sending a change… |
| `maxDelay` | 0.3 | …but never hold a change back longer than this |
| `flashAfterArea` | 6 | Full flashing refresh after this many screens' worth of partial updates |
| `normalWave` | `GL16` | E-ink waveform for normal updates |
| `fastWave` | `""` (off) | Fast black-and-white waveform for small updates, e.g. `DU` |
| `fastMaxArea`, `cleanupDelay` | 0.08, 0.7 | When `fastWave` is on: largest update it's used for (fraction of the screen), and the delay before areas drawn with it are redrawn in greyscale |

`DU` for typing isn't properly tried yet. A first test (5 Dec 2026) never reached the Kindle because of a bug,
since fixed; only its faster timing settings were felt, and those felt worse than the defaults above.

## Troubleshooting

- **"Still looking for your Mac... Is it awake?"**: a sleeping Mac can't be reached. Touch its keyboard or trackpad;
  the Kindle connects by itself a little later. Just after waking, this can take a minute or two.
- **"Waiting for your Mac... If it's locked, unlock it."**: the Mac only adds the Kindle display while its own
  screen is on and unlocked.
- **"Kindle Screen isn't running on your Mac"**: the app was quit (▯ → Quit Kindle Screen). Open it from
  /Applications; the Kindle connects by itself within a few seconds. To stop the Kindle without closing the app,
  use ▯ → **Disconnect Kindle** instead.
- **"Can't reach the Mac - looking for it..."** during use: make sure both are on the same Wi-Fi. The Kindle keeps
  looking for about two minutes, then gives itself back.
- **Smudgy screen**: ▯ → **Clean Refresh**.
- **No "Kindle" display on the Mac**: it only appears while the Kindle is in Mac Screen mode, and only with Screen
  Recording permission. Check the status line at the top of the ▯ menu, or ask the app:
  `curl "http://127.0.0.1:8766/status?t=$(cat ~/Library/Application\ Support/KindleScreen/token)"`.
  macOS remembers settings per display identity, and once it remembered something that stopped the landscape
  display from ever switching on. If the display never comes up, the app now switches to a fresh identity by
  itself (up to twice), so this should fix itself.
- **Dev link**: `python3 dev/devserver.py` on the Mac, then tap **Mac Screen - Dev Link** on the Kindle. Run
  commands with `python3 dev/kctl.py 'uname -a'`; save the Kindle's screen with `python3 dev/kshot.py out.png`. The
  dev link stops by itself after 2 hours, or after 10 minutes without reaching the dev server (so tapping it by
  mistake is harmless). While it runs, the Kindle stays awake and its power button won't lock it.

## Not done

- **Touch.** Tapping the Kindle doesn't click on the Mac. It isn't needed for reading and typing on the Mac's own
  keyboard, and would need a custom program on the Kindle.
- **Charging while connected over USB** (needs USB networking instead of Wi-Fi).

## Licence

MIT, see [LICENSE](LICENSE). FBInk and the WinterBreak jailbreak are separate projects under their own licences and
are not included here.
