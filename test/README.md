Runs `viewer.lua` on Lua 5.1 against a small stand-in for Rex's block API and the real `mapd.mjs`:

    (cd ../rexmap && bun install --frozen-lockfile)
    uv run --with lupa --with pillow python run_test.py FOLDER   # FOLDER gets the pictures

The style and the overlay are in `fixtures/` and need no network. If FOLDER holds its own `style.json` or
`japan.geojson`, that one is used.
