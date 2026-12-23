# Strategist

A stratagem counter for Scholar in Final Fantasy XI, for Windower 4. It shows while Scholar is your main or support job.

![Strategist](preview.png)

- **Left:** one segment per stratagem charge, lit while you hold it.
- **Middle:** a book in the colour of the active Arts (white for Light Arts, purple for Dark Arts, grey for none).
- **Right:** a bar that fills as the next charge comes back, with the time above the book.
- **Tabula Rasa:** the counter smokes, its lit parts pulse, and the time reads ∞.

The number of segments and the recharge time follow your level, job points and support job level.

## Install

1. Copy the `strategist` folder into `Windower/addons/`.
2. In game: `//lua load strategist`. To load it every time, add `lua load strategist` to `Windower/scripts/init.txt`.

## Commands

| Command | What it does |
|---|---|
| `//strategist on` | Show the counter (the default) |
| `//strategist off` | Hide it |
| `//strategist reset` | Put it back at its starting place |

`//strat` works as a short form of `//strategist`.

Drag the counter with the mouse to move it. Its place and the on / off setting are kept per character in `data/`.

It only reads your job, buffs and ability recasts through Windower. It sends nothing to the game.
