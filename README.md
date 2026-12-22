# Blood Launcher

A keyboard launcher for macOS, written in [Blood](https://blood-lang.org/). It is a port of Pulse and finds apps and commands, picks emoji and keeps a clipboard history.

| Shortcut | Opens |
| --- | --- |
| ⌘Space | The launcher. The menu bar icon offers other shortcuts. |
| ⌘\ | Clipboard history |
| ⌃⌘Space | Emoji picker |

Pulse uses the same shortcuts. While Pulse runs, Blood Launcher leaves them to it, and takes them over once you quit Pulse.

The first launch copies Pulse's clipboard history, recent emoji and settings to `~/Library/Application Support/Blood Launcher`. Pulse's own files stay as they are.

## Building

`nix develop` or `direnv allow` puts Blood 0.0.19 on the path. The app also needs Xcode for its icon and its Objective-C, and macOS 15.

```sh
just install
```
