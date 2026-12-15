# uview

A minimal macOS image viewer built to be clean, quick and customisable.

- Shows the image in a plain window with no title bar, and hides the controls until you move the pointer near them
- Has its own file browser with previews, search and sorting
- Vim inspired hotkeys in both the viewer and the browser
- Keeps your zoom and position when you switch image, which is useful for comparing similar images
- Keeps pixel art sharp when you zoom in

## Install

Requires macOS 13 or later and Swift.

With Homebrew:

```sh
brew tap andples/tap
brew trust andples/tap   # needed on Homebrew 6 and later
brew install andples/tap/uview
```

Or from a clone of this repo:

```sh
./scripts/build-app.sh --install
```

The script builds `uview.app` into `/Applications` and links the `uview` command into `~/.local/bin`.

## Usage

```sh
uview photo.png         # open an image, and step through the rest of its folder
uview a.png b.png       # open only these images
uview ~/Pictures        # open a folder
uview --set-default     # make uview the default app for images
uview --unset-default   # go back to Preview
uview --config          # open the config in $EDITOR
```

uview keeps running in the background after you close its window, so that the next image opens
faster. `⌘Q` quits it.

## Keys

### Viewer

| Key | Action |
|---|---|
| `h` `l`, `j` `k` or the arrow keys | previous and next image |
| `gg` / `G` | first and last image |
| `+` `-`, scroll or pinch | zoom |
| `0` / `1` | fit to the window / actual size |
| `f` / `space` / `enter` | full screen |
| `o` / `esc` | file browser |
| `,` | settings |
| `⌘W` | close the window, or go back to the browser if you opened the image from there |

These can be changed in the `[keys]` section of the config.

### Browser

| Key | Action |
|---|---|
| `j` `k` `ctrl-d` `ctrl-u` `gg` `G` | move through the list |
| `l` / `enter` / `space` | open |
| `h` / `esc` | go up a folder |
| `/` | search |
| `s` then `n` `m` `c` `s` `t` | sort by name, modified, created, size or type |
| `S` | reverse the sort |
| `v` | select several images |
| `x` / `dd` | move to the Bin |
| `u` | undo a move to the Bin (press again to undo earlier ones) |
| `'` then `1` to `9` | recent folders |
| `~` | home folder |

Counts work as they do in vim, so `10j` moves down ten rows and `3dd` moves three images to the Bin.

## Config

The config is at `~/.config/uview/config.toml`, with the following settings:

```toml
background = "#1e1e1e"   # colour behind the image; #rrggbbaa makes it see-through
margin = 0               # px between the window and the screen edge
persist_zoom = true      # keep zoom and position when switching image
pixel_art = "auto"       # sharp scaling for pixel art: "auto", "on" or "off"
controls_fade_ms = 150   # fade time of the controls
prefetch = 1             # images loaded ahead on each side
```

uview creates the file the first time it runs, and applies your edits as soon as you save them.

## Development

```sh
swift run uview --foreground image.png
swift test
```

uview is written in Swift and AppKit, with no other dependencies.

## License

MIT
