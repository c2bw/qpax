"""Paired bootstrap with nine alternating batches in each of three VMs."""
from collections import defaultdict
from pathlib import Path
import random
from statistics import median, geometric_mean

root = Path("bench/results")
times = defaultdict(list)
for vm in range(1,4):
    for line in (root / f"dynamic-{vm}.tsv").read_text().splitlines():
        cap, period, batch, impl, size, us, reds = line.split()
        group = times[(int(cap), int(period), impl)]
        assert len(group) == (vm-1)*9 + int(batch)-1
        group.append(float(us))

keys = [(c,p) for c in [256,4096,16384] for p in (8,1)]
def score(indices):
    def typical(key):
        return median(times[key][i] for i in indices)
    return geometric_mean(typical((c,p,"cow"))/typical((c,p,"qp")) for c,p in keys)

print("capacity period cow_us qpax_us cow/qpax")
for c,p in keys:
    a,b = [median(times[c,p,k]) for k in ("cow","qp")]
    print(c,p,f"{a:.4f} {b:.4f} {a/b:.3f}")
random.seed(9204)
samples = sorted(score([9*v+random.randrange(9) for v in range(3) for _ in range(9)]) for _ in range(3000))
print(f"geomean {score(range(27)):.3f}x [{samples[75]:.3f}, {samples[2924]:.3f}]")
print("VMs", *(round(score(range(v*9,v*9+9)),3) for v in range(3)))
