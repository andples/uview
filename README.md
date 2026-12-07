# uview

A minimal, fast image viewer for macOS. No title bar, no shadow, no bezels: the image and nothing else.

- Opens nearly full screen, with the image fitted inside.
- Controls stay hidden until the pointer nears the edge they sit on.
- Zoom and pan carry over when you switch image, for comparing same-sized images.
- Decodes the neighbouring images ahead of time, so switching is instant.
- Keeps pixel art sharp instead of smoothing it.
- Stays loaded after the window closes (no Dock icon), so the next open is instant. `⌘Q` quits it.

## Install

```sh
./scripts/build-app.sh --install
```

This builds `build/uview.app`, copies it to `/Applications` and links the `uview` command into
`~/.local/bin`.

## Command

```
uview <files or folders...>   open them; one file also browses its folder
uview --set-default           make uview the default viewer for images
uview --unset-default         give images back to Preview
uview --config                open the config file in $EDITOR
uview --version
```

Several files browse just those files, in the order given.

## Keys

| Key | Does |
|---|---|
| `←` / `→` | Previous / next image |
| `home` / `end` | First / last image |
| Scroll or pinch | Zoom towards the pointer |
| Drag | Pan |
| Double-click | Switch between fit and 100% |
| `0` | Fit to the window |
| `1` | 100% |
| `=` / `-` | Zoom in / out |
| `F` | Full screen (instant, no separate Space) |
| `,` | Settings |
| `esc` / `Q` / `⌘W` | Close |

Keys match the character typed, so they follow the keyboard layout. All of them can be changed
under `[keys]` in the config.

## Config

`~/.config/uview/config.toml`, created on first run. Saving the file changes the open window
straight away. The settings card (`,`) edits the same file.

```toml
background = "#1e1e1e"   # colour behind the image; #rrggbbaa makes it see-through
margin = 0               # px between the window and the screen edge
persist_zoom = true      # keep zoom and pan when switching image
pixel_art = "auto"       # nearest-neighbour scaling: "auto", "on" or "off"
controls_fade_ms = 150   # fade time of the hover controls
prefetch = 1             # images decoded ahead on each side
```

`pixel_art = "auto"` uses nearest-neighbour for small images blown up, and for anything at 4x or more.

## How it's built

Swift and AppKit, built with SwiftPM; no Xcode project. One binary is both the app and the command.

- `Canvas.swift`: the image, drawn through a `CALayer`; zoom and pan.
- `ImageStore.swift`: ImageIO decoding off the main thread, downsampled to the screen, with a small
  LRU cache. Full resolution is decoded only when the zoom needs it.
- `Controls.swift`: the hover controls.
- `Settings.swift`: the settings card.
- `Config.swift`: the config file, its parser and the file watcher.
- `Viewer.swift`: the window, the file list and the actions.
- `main.swift`: the command line.

To check the look without a screen recording:

```sh
UVIEW_SNAPSHOT=/tmp/u.png UVIEW_ACTIONS=next,zoom_in,controls .build/release/uview --foreground a.png
```

`UVIEW_ACTIONS` takes action names from `[keys]`, plus `controls` to reveal the hover controls.
`UVIEW_TIMING=1` prints the time to the first image.
