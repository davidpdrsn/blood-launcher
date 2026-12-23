# Blood Launcher development

Blood Launcher is a port of Pulse, the Rust launcher in `~/code/launcher`, to [Blood](https://blood-lang.org/). It copies Pulse's look, keys and files on disk.

When you finish a task, commit your changes with `git`, not `but`.

Do not write or run tests. Do not add code comments.

Use the dev shell with `direnv allow` or `nix develop`. Use the justfile for builds and captures. Run `blood pkg lock` after changing `package.blood`. `blood guide` explains the language.

- `src/` holds the app in Blood. `native/` holds the Objective-C that talks to macOS and draws the panels. `src/mac.blood` declares its functions.
- `just render apps` captures the panel in `target/captures/`. Other scenes are `empty`, `window`, `appearance`, `screen-saver`, `sleep`, `installed`, `long`, `no-match`, `emoji`, `emoji-search`, `emoji-empty`, `clipboard`, `clipboard-pdf`, `clipboard-files`, `clipboard-actions`, `clipboard-types` and `clipboard-empty`.
- `just render clipboard --play "type:http key:0:63233 click:200:240 wheel:200:300:-200"` sends events before the capture. A key takes its modifiers, 1 for Command, 2 for Shift, 4 for Option and 8 for Control, then its code. `wait:2000` pauses for two seconds. `src/play.blood` reads them.
- `--record DIR --play "show:launcher wait:400 key:0:63232 type:s wait:500"` saves every frame at 60 frames per second as a transparent PNG while a panel shows. `show:` opens `launcher`, `emoji` or `clipboard`, and `wait:` counts in the recording's own time. Send a key after `show:`, since that focuses the field.
- `--animation Halo --progress 45` captures an opening animation partway. `--history DIR` shows another clipboard history. Point it only at a copy, since opening a history cleans it up.
- `just verify` signs the release bundle and captures every scene with its executable.
- Always run `just install` after implementing a change. It replaces `/Applications/Blood Launcher.app` and starts it in the background.

Keep headless runs separate from macOS actions. Never send keys to the user's desktop, move real windows, change system appearance, start the screen saver or put the Mac to sleep during headless runs. The installed scene can read application names and icons but must not launch apps or save history. Emoji and clipboard scenes must use fixtures and never read or change the system clipboard.
