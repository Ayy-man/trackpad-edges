# Trackpad Edges

A small menu bar app for MacBook trackpads (and the Magic Trackpad).

![The four gestures: slide the right edge for volume, slide the left edge for brightness, tap the top right corner to mute, double tap the top left corner to play or pause](docs/demo.gif)

- Slide one finger along the **right edge** to change the volume.
- Slide one finger along the **left edge** to change the brightness of the display the pointer is on.
- Tap the **top right corner** to mute or unmute. Double tap the **top left corner** to play or pause.
- A small pill at the top of the screen shows the level while it changes.

A Magic Trackpad works alongside the built-in trackpad. Each one is measured with its own size, so a corner is the same 14 mm square on both, and the settings window's picture takes the shape of whichever you touched last.

Brightness follows the pointer: on the Mac's own screen it changes that screen, and on an external monitor it changes that monitor, over the control channel the display cable carries (DDC/CI). A monitor that answers is read before each slide, so its own buttons and other apps stay in step. A monitor that takes commands but never answers is set from the level this app last gave it, starting at one half. If a slide changes nothing on a monitor, switch DDC/CI on in the monitor's own menu.

While you slide, the cursor stays where it was. Which edge and corner does what, how wide the edges are and how far you slide for the full range are all settings.

## Build and install

You need macOS 14 or later and the Xcode Command Line Tools (`xcode-select --install`). Xcode itself is not needed.

```sh
scripts/build-app.sh             # builds build/Trackpad Edges.app and checks its signature
scripts/build-app.sh --install   # also copies it to /Applications (quits a running copy first)
```

Then open **Trackpad Edges** from Applications. It has no Dock icon; look for the hand-on-a-pad icon in the menu bar. The first time it opens, it shows its settings window.

The app is signed ad hoc (there is no developer certificate involved), which is fine for a Mac you built it on.

## The one permission

The app asks for **Accessibility** (System Settings > Privacy & Security > Accessibility). It uses it for three things: keeping the cursor still while you slide, holding back the click a corner tap would otherwise make, and sending the play/pause, next and previous keys.

The click hold only applies when "Tap to click" is on in System Settings. With it off, every click is a real press of the trackpad, so the app never holds one back, and a press in a corner is treated as a click and not as a tap.

Without it the app still works in a reduced way. Volume, brightness and mute still change, but apps see the cursor move during a slide, a corner tap also clicks if tap to click is on, and the media keys are not sent. The menu shows "Accessibility permission needed" with a "Grant…" item until it is granted; the app notices within a couple of seconds, with no restart.

## Settings

Click the menu bar icon and choose **Settings…**. Opening the app again while it is running does the same, which helps if the icon is hidden behind the notch.

- **General:** enabled, open at login, show level pill, haptic feedback.
- **Edges:** what each edge does (none, volume, brightness), the edge width, the travel for the full range, and reverse direction.
- **Corners:** an action for each corner (none, play/pause, mute, next track, previous track), single or double tap, and the corner size.
- **Permission:** whether Accessibility is granted, with a button to the right pane.

The picture at the top shows the edges and corners at their real size and a dot for each finger on the pad. "Restore defaults" puts everything back.

The menu's **Enabled** item switches the whole thing off and on without quitting.

## Uninstall

1. Turn off "Open at login" in the settings, then choose **Quit Trackpad Edges** from the menu.
2. Delete `/Applications/Trackpad Edges.app`.
3. To remove its saved settings and its Accessibility entry:

```sh
defaults delete local.trackpad-edges
tccutil reset Accessibility local.trackpad-edges
```

## Known limits

- **External monitors are only reached on Apple silicon, over a direct cable or a dock that passes DDC/CI through.** Monitors behind DisplayLink adapters, and some HDMI ports and hubs, show "No brightness control" instead. Two identical monitors with the same serial number cannot be told apart and may be swapped.
- **Rebuilding means granting Accessibility again.** An ad hoc signature changes with every build, so macOS treats a rebuilt app as a new one even though the switch still looks on. `scripts/build-app.sh --install` clears the old entry when it replaces an installed copy, and the app opens its settings window at the next launch to say the permission is missing; choose "Open System Settings…" there and switch it on again.
- **It relies on private macOS frameworks** for the trackpad's raw touches and for brightness. A macOS update can break either. `TrackpadEdges --diagnose` reports what still works.
- **Brightness is the built-in display's.** With the lid closed it falls back to the first display macOS lets it control, and many external monitors offer none; the pill then says "No brightness control".
- **Some outputs have no volume control** (HDMI, some USB audio). The pill says "No volume control" instead of pretending.
- **A slide must start in the edge strip, with one finger.** A touch that starts elsewhere and drifts to the edge does nothing, on purpose. A touch that starts in the strip and heads sideways is left alone as a pointer move, and a slide ends if the finger travels more than 20 mm in from where it landed.
- **Touches are ignored while you type or press.** A touch that lands, starts sliding or finishes a tap within 0.4 s of a key press is ignored (a palm brushing the pad), and so is a slide that starts with the trackpad button held down (selecting text along the edge). Very large contacts are treated as a palm. The palm size cutoff has not been measured against real palms; it is `maxFingerSize` in `Sources/EdgeCore/Tuning.swift`.
- **The last 24 ms of a slide are dropped**, so the fingertip peeling off the glass does not nudge the level as you let go.
- **With tap to click on, a real press in a corner that has an action can be lost**: the app cannot tell it from the click a tap makes until the finger lifts.
- **Double tap corners let the first tap through.** The first tap of a pair still clicks if tap to click is on; only the second is held back.
- **The media keys go wherever macOS sends them**, the same as the keyboard's keys.
- **The build is for this Mac's processor only.** The brightness pill appears on the display whose brightness is changing; the other pills appear on the screen you are working on.

## For development

```sh
swift build --disable-sandbox          # debug build of the bare binary
scripts/test.sh                        # the gesture engine's unit tests
.build/debug/TrackpadEdges --diagnose  # command line checks of the system layer
.build/debug/TrackpadEdges --selftest  # scripted slides and taps against the real machine
.build/debug/TrackpadEdges --watch     # dry run: what the gesture engine makes of your real touches
swift scripts/make-icon.swift          # redraw Resources/AppIcon.icns
swift scripts/make-demo.swift          # redraw docs/demo.gif, the animation at the top of this page
```

`--watch` listens to the real trackpads for 30 seconds (`--seconds N` for longer) and prints one line per touch: which trackpad, where the finger landed in millimetres, how far it moved and what the gesture engine made of it. It changes nothing and needs no permission, so it is the quick way to see why a slide or tap was or was not picked up. The installed app takes the same flags: `"/Applications/Trackpad Edges.app/Contents/MacOS/TrackpadEdges" --watch`.

`--selftest` plays a scripted finger through the real app logic: a slide up and back down on each edge and two taps in the top right corner. It changes the volume, brightness and mute for a few seconds, holds the cursor during the two slides, then puts everything back exactly and prints PASS or FAIL for each check. It never sends a media key and never reads or writes the saved settings. `--selftest --hold 3` keeps the pill up for three seconds after each step.

The code is in three parts: `Sources/EdgeCore` (the gesture engine, pure logic), `Sources/EdgeSystem` (touch frames, volume, brightness, media keys, cursor) and `Sources/TrackpadEdges` (the app: wiring, pill, settings window, menu bar item).
