<p align="center">
  <img src="docs/icon.png" width="128" alt="Blood Launcher icon">
</p>

# Blood Launcher

A keyboard launcher for macOS, written in [Blood](https://blood-lang.org/). It finds apps and commands, picks emoji and keeps a clipboard history.

<p align="center">
  <img src="docs/launcher.png" width="534" alt="The launcher with results for the letter s">
</p>

| Shortcut | Opens |
| --- | --- |
| ⌘Space | The launcher. The menu bar icon offers other shortcuts. |
| ⌘\ | Clipboard history |
| ⌃⌘Space | Emoji picker |

Clicking the Dock icon opens the launcher too. Apps you install or remove appear in or leave the results within a few seconds.

Besides apps, the launcher finds commands that move the front window to the left half, the right half, the center or the full screen, switch between Light and Dark appearance, start the screen saver and put the Mac to sleep.

<p align="center">
  <img src="docs/emoji.png" width="560" alt="The emoji picker">
</p>

<p align="center">
  <img src="docs/clipboard.png" width="800" alt="The clipboard history with a preview of an image">
</p>

Settings and the clipboard history are in `~/Library/Application Support/Blood Launcher`.

## Building

You need macOS 15, Xcode, [just](https://just.systems/) and Blood 0.0.19.

```sh
just build
just render apps
```

`just render` draws a panel to `target/captures/` without opening a window.

`just install` builds the release app, signs it and puts it in `/Applications`. Change `identity` in the `justfile` to your own signing certificate first.
