from collections import defaultdict
from pathlib import Path
from statistics import median

import sys
reads = sys.argv[1:] == ["reads"]
prefix = "reads-" if reads else ""
kinds = ("latest", "oldest", "uniform") if reads else ("insert", "duplicate", "mixed")

data = defaultdict(list)
for version in ("map", "pages"):
    for vm in range(1, 5):
        path = Path(f"bench/results/storage/{prefix}{version}-{vm}.tsv")
        for line in path.read_text().splitlines():
            cap, kind, batch, *measurements = line.split()
            rows = data[int(cap), kind, version]
            assert len(rows) == (vm - 1) * 9 + int(batch) - 1
            rows.append(tuple(map(float, measurements)))

print("capacity kind map_us pages_us ratio" + ("" if reads else " map_red pages_red map_words pages_words map_live pages_live"))
for cap in (256, 4096, 16384):
    for kind in kinds:
        old, new = [
            [median(col) for col in zip(*data[cap, kind, version])]
            for version in ("map", "pages")
        ]
        print(cap, kind, f"{old[0]:.4f} {new[0]:.4f} {old[0]/new[0]:.2f}x",
              *(f"{v[i]:.1f}" for i in range(1,len(old)) for v in (old, new)))
