"""Fills a simulator card with made-up throws (never real ones: public repo).

    card.py <Files folder> <glider id> <model id> <model name> [throws per set]

440 throws in 40 sets for the simulator's own model, as many for another plane,
settings for both, and a full trouble log. Same dates every time.
"""
import sys

files, gid, mid, name = sys.argv[1:5]
PER = int(sys.argv[5]) if len(sys.argv) > 5 else 11      # throws per set
T = 1790000000
L, E = [], []
for g, base in ((gid, 100), ("G9", 200)):
    for s in range(1, 41):
        if s > 1:
            E.append(f"{T + s * 1000 - 5},{g},change,{s},,,,,,")
        for k in range(PER):
            L.append(f"{T + s * 1000 + k * 60},{g},{base + s + k},ft,{s},ok,")
put = lambda n, rows: open(f"{files}/{n}", "w").write("\n".join(rows) + "\n")
put("gliders.csv", [f"{gid},{mid},{name}", "G9,9|9,Other Plane"])
put("launches.csv", L)
put("events.csv", E)
put("config.csv", [f"{gid},floor,40", "G9,floor,55"])
put("diag.csv", [f"{T + i},{gid},boot,made up" for i in range(340)])
