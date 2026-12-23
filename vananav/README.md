# VanaNav

A round, north-up minimap for Final Fantasy XI, for Windower 4.

- The map of the zone around you, read from the game's own files (nothing to download or extract).
- Party members, other players, NPCs and monsters as dots; your target is marked.
- A zone timer.
- Two frame styles, a size you choose, zoom with the mouse wheel, and buttons on the frame for what is shown.

## Install

1. Copy the `vananav` folder into `Windower/addons/`.
2. In game: `//lua load vananav`. To load it every time, add `lua load vananav` to `Windower/scripts/init.txt`.

## Commands

| Command | What it does |
|---|---|
| `//vananav on` | Show the minimap (the default) |
| `//vananav off` | Hide it |
| `//vananav style a` / `style b` | Choose the frame |
| `//vananav size <160-480>` | Its size in pixels |
| `//vananav reset` | Put it back at its starting place |
| `//vananav status` | What it is showing, and any problem |

Drag it to move it; scroll over it to zoom. What you set is kept per character in `data/`.

## The renderer

Windower cannot crop or mask an image, so the round picture is drawn by a small native module, `bin/vananav-<version>.dll`. It only computes pictures in its own memory and writes them under `data/minimap/` for Windower to show. It does not read or write game memory, hook anything, or send anything to the game. Without that file nothing is shown.
