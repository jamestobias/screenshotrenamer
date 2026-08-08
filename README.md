# Screenshot Renamer

**Name, convert, compress, and auto-title your Mac screenshots the moment you take them.**

A tiny native macOS menu-bar app that pops up a rename box the instant you take a
screenshot — with the name already filled in from the text it reads on screen — then
saves the file to your Desktop in your chosen format and size.

No dependencies, no frameworks to install, no account, nothing leaves your Mac. It's a
single Swift file you compile yourself in a few seconds.

> **Requirements:** macOS 11 (Big Sur) or later, and Apple's Command Line Tools
> (`xcode-select --install`). No full Xcode needed.

**Your flow:**

1. Take a screenshot (⌘⇧3 / ⌘⇧4 as usual)
2. A small window appears with a preview, a text box, and save options
3. The name box is **pre-filled** with a smart guess read from the screenshot — keep it,
   tweak it, or type your own → pick your format/size → **Save to Desktop** → done

**Auto-named (new):** the app reads the text in each screenshot on-device using Apple's
Vision framework and suggests the most prominent line (a window title, headline, or
label) as the file name. It's completely offline — no internet, no API, no cost — and
the suggestion is pre-selected, so if you'd rather name it yourself, just start typing
and it's replaced. If nothing readable is found, the box simply stays empty.

**Save options (new):**

- **Format** — keep it a **PNG** (lossless, larger) or convert to **JPEG** (much smaller).
- **Quality** — for JPEG, a slider from 30–100%. 80% is a great "web" default: big size
  drop, hard to tell apart from the original.
- **Resize** — optionally shrink to a max width (2560 / 1920 / 1280 px) for web use.
  1920 px is the recommended web size. Full-resolution Retina screenshots are often
  2× bigger than they need to be.
- A live **size estimate** shows the resulting file size (and % of the original) and
  updates as you change any option — so you can dial in "small but still sharp" by eye.

---

## How it works (the honest version)

macOS has no supported way to intercept a screenshot *before* it's written to
disk. So this app does the next best thing, which is how every "rename before
save" tool works:

- It quietly redirects your screenshots to a hidden staging folder
  (`~/Library/Application Support/ScreenshotRenamer/Inbox`) instead of the Desktop.
- It watches that folder. The instant a screenshot lands, the rename window pops up.
- When you hit **Save**, it moves the renamed `.png` to your **Desktop**.

Net effect: nothing ever appears on your Desktop until *after* you've named it.

---

## Setup (about 2 minutes, one-time)

### 1. Make sure you have Apple's compiler

Open **Terminal** and run:

```bash
xcode-select --install
```

If it's already installed, macOS will just say so. (You do **not** need the full
Xcode app — only the Command Line Tools.)

### 2. Build the app

In Terminal, `cd` into this folder and run:

```bash
chmod +x build.sh
./build.sh
```

This produces `ScreenshotRenamer.app` right next to the script.

> Because you're compiling it yourself locally, macOS Gatekeeper won't block it —
> no "unidentified developer" warning, no need to right-click → Open.

### 3. Launch it

```bash
open ScreenshotRenamer.app
```

A 📸 icon appears in your menu bar. That's it — take a screenshot and the rename
window will appear.

### 4. (Optional) Start it automatically at login

- Move `ScreenshotRenamer.app` to your **Applications** folder.
- Go to **System Settings → General → Login Items**.
- Click **+** under "Open at Login" and add **ScreenshotRenamer**.

---

## Using it

- **Save to Desktop** (or press Return): renames + re-encodes the file with your chosen
  format, quality, and size, then drops it on your Desktop.
- **Keep original** (or press Esc): saves the untouched original PNG to the Desktop with
  macOS's default name — so a screenshot is never lost.
- Illegal filename characters (`/`, `:`) are converted to `-` automatically, and the
  right extension (`.png` / `.jpg`) is added for you. Name collisions get ` 2`, ` 3`, etc.

**On quality vs. size:** JPEG is best for photos and general screenshots and gives the
biggest savings. PNG stays pixel-perfect and is better for shots of text/UI where you
want zero artifacts — there, use **Resize** to cut the size instead of switching format.
When saving JPEG, any transparency (e.g. window-shadow screenshots) is flattened onto
white so it never comes out with a black background.

### Menu bar (📸) options

- **Open Inbox Folder** — see the staging folder.
- **Restore Default Screenshot Folder** — points screenshots back at the Desktop.
- **Quit** — stops the app.

---

## Turning it off / uninstalling

1. Click the 📸 menu → **Restore Default Screenshot Folder** (or run the command below).
2. Click the 📸 menu → **Quit**.
3. Remove it from Login Items if you added it there.
4. Delete `ScreenshotRenamer.app`.

To restore the screenshot location manually from Terminal:

```bash
defaults delete com.apple.screencapture location
killall SystemUIServer
```

---

## First-run permission note

The very first time it moves a file to your Desktop, macOS may ask to let
ScreenshotRenamer access your **Desktop folder** — click **OK / Allow**. This is
the standard macOS privacy prompt and only appears once.

---

## Troubleshooting

- **The window doesn't appear when I screenshot.** Check the 📸 icon is in the
  menu bar. Confirm screenshots are being redirected: `defaults read
  com.apple.screencapture location` should print the Inbox path. If it doesn't,
  quit and relaunch the app.
- **Screen recordings (.mov) aren't caught.** By design — it only handles `.png`
  screenshots.
- **I copied a screenshot to the clipboard (⌃ held).** Those never touch disk, so
  there's nothing to rename — expected.

---

## Want a different flavor?

This is a single Swift file (~560 lines), easy to tweak. Ideas for forks / PRs:

- A full Xcode project instead of the build script.
- A "Discard" (move to Trash) button.
- A dropdown of your recent names, or a fixed save folder other than the Desktop.
- AI-generated descriptive titles for screenshots with little or no text (would require
  an external vision API + key — the current auto-naming is on-device OCR only).

---

## License

[MIT](LICENSE) © James Tobias. Do whatever you like with it — just keep the copyright
notice. If you improve it, PRs are welcome.

## Credits

Built as a single-file AppKit + Vision utility. On-device text recognition is powered by
Apple's [Vision](https://developer.apple.com/documentation/vision) framework, so
auto-naming works entirely offline.
