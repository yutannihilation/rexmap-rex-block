"""Runs viewer.lua on Lua 5.1 against mock_rex.lua and the real mapd.mjs, and saves what the pane would show."""
import atexit, json, os, shutil, subprocess, sys, tempfile, time
from lupa import lua51
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
PLUGIN = os.path.join(HERE, "..", "rexmap")
if len(sys.argv) != 2:
    sys.exit("usage: run_test.py FOLDER   (FOLDER gets the pictures; its own style.json and japan.geojson are used if it has them)")
DATA = os.path.abspath(sys.argv[1])  # the block takes full paths only
calls = []

# A cache of its own, set before viewer.lua reads it. The socket of the warm server is in it, so the test
# starts the mapd.mjs beside it and never gets its pictures from a server that an installed copy left running.
CACHE = tempfile.mkdtemp(prefix="rexmap-test-")
os.environ["XDG_CACHE_HOME"] = CACHE
servers = []

@atexit.register
def cleanup():
    for p in servers: p.terminate()
    try:
        for p in servers: p.wait(timeout=10)
    finally:
        shutil.rmtree(CACHE, ignore_errors=True)

lua = lua51.LuaRuntime(unpack_returned_tuples=True)
mock = lua.eval("dofile(...)", os.path.join(HERE, "mock_rex.lua"))
g = lua.globals()

def to_py(t):
    if lua51.lua_type(t) != "table": return t
    keys = list(t.keys())
    if keys and all(isinstance(k, int) for k in keys): return [to_py(t[i]) for i in range(1, len(keys) + 1)]
    return {k: to_py(v) for k, v in t.items()}

def exec_(argv, opts=None):
    argv = [str(a) for a in to_py(argv)]
    opts = to_py(opts) if opts else {}
    calls.append(argv[0] + " " + (argv[2] if argv[0] == "node" else argv[-1]))
    try:
        r = subprocess.run(argv, capture_output=True, timeout=opts.get("timeout", 30))
    except FileNotFoundError as e:
        return None, str(e)
    return lua.table(ok=r.returncode == 0, code=r.returncode, stdout=r.stdout, stderr=r.stderr, timed_out=False)

def start(argv, opts=None):
    argv = [str(a) for a in to_py(argv)]
    calls.append("start " + argv[2])
    servers.append(subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True))
    return lua.table(pid=1)

g.rex.exec = lua.eval("function(run, start, path) return setmetatable({ start = start, login_path = path }, { __call = function(_, a, o) return run(a, o) end }) end")(exec_, start, lambda: os.environ["PATH"])
g.rex.sleep = time.sleep
g.rex.json.encode = lambda t: json.dumps(to_py(t))
lua.eval("function(p) arg = nil; dofile(p) end")(os.path.join(PLUGIN, "viewer.lua"))

def save(grid, w, h, name):
    im = Image.new("RGB", (w, h * 2), (30, 30, 30))
    text = []
    hexa = lambda c, d: tuple(int(c[i:i + 2], 16) for i in (1, 3, 5)) if isinstance(c, str) else d
    for y in range(1, h + 1):
        line = ""
        for x in range(1, w + 1):
            cell = grid[y][x]; line += cell.c
            bg = hexa(cell.bg, (30, 30, 30)); fg = hexa(cell.fg, (200, 200, 200))
            top, bottom = (fg, bg) if cell.c == "▀" else (bg, bg)
            if cell.c not in (" ", "▀"): top = bottom = (90, 90, 90)
            im.putpixel((x - 1, (y - 1) * 2), top); im.putpixel((x - 1, (y - 1) * 2 + 1), bottom)
        text.append(line)
    im.resize((w * 6, h * 12), Image.NEAREST).save(os.path.join(DATA, name))
    return text

def show(self, w, h, name):
    mock.draw(self, w, h)            # the first draw tells the block its size
    mock.tick()                      # the timer makes the picture
    text = save(mock.draw(self, w, h), w, h, name)
    print(name, "|", text[0].rstrip()); print(" " * len(name), "|", text[-1].rstrip())
    return text

def fixture(name):
    own = os.path.join(DATA, name)
    return own if os.path.exists(own) else os.path.join(HERE, "fixtures", name)

style = fixture("style.json")
blk = mock.block(lua.table(style=style, geojson=fixture("japan.geojson")))
mock.declared.create(blk)
show(blk, 110, 34, "t1_fit.png")
assert blk.err is None, blk.err
assert abs(blk.view.lng - 137.5) < 1 and blk.frame.cols == 110 and blk.frame.height == 32, (blk.view.lng, blk.frame.cols)
z0 = blk.view.zoom
for k in "i", "i", "l", "j":        # keys pressed quickly: one picture for all of them
    mock.declared["keys"][k](blk)
n = len(calls); show(blk, 110, 34, "t2_keys.png")
assert len(calls) == n + 1, calls[n:]
assert abs(blk.view.zoom - (z0 + 1)) < 1e-6 and blk.view.lng > 137.5, to_py(blk.view)
show(blk, 80, 20, "t3_resized.png")
assert blk.frame.cols == 80 and blk.frame.height == 18
r = mock.declared.methods.fly.run(blk, lua.table(lng=-0.12, lat=51.5, zoom=1))
show(blk, 80, 20, "t4_fly.png")
print("view:", to_py(mock.declared.methods.view.run(blk)))
assert abs(blk.view.lng + 0.12) < 1e-6
mock.declared.methods.overlay.run(blk, lua.table(path="/no/such.geojson"))
t = show(blk, 80, 20, "t5_error.png")
assert blk.err and "ENOENT" in blk.err, blk.err
# A block that Rex brings back: create runs again with the saved state.
blk2 = mock.block(lua.table(style=style), lua.table(lng=10.0, lat=50.0, zoom=2.0, style=style))
mock.declared.create(blk2); show(blk2, 60, 16, "t6_restored.png")
assert abs(blk2.view.lng - 10) < 1e-6 and blk2.err is None
print("calls:", calls)
print("OK")
