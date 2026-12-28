import collections, random, statistics as st
from pathlib import Path
random.seed(9204)
data=collections.defaultdict(list)
tails=collections.defaultdict(list)
for vm in (1,2,3):
 for line in Path(f'bench/results/{vm}.tsv').read_text().splitlines():
  key,*v=line.split('\t')
  if key=='hash': continue
  if key=='tail':
   tails[v[0],v[1]].extend(map(float,v[2:]))
  else: data[key,v[0]].append(list(map(float,v[1:])))
def med(k,impl,c,idx=range(27)):
 return st.median(data[k,impl][i][c] for i in idx)
def score(keys,idx):
 return st.geometric_mean(med(k,'erl',6,idx)/med(k,'qp',6,idx) for k in keys)
for op in ["enc","dec","duplicates","insertions"]:
 keys=[k+'-'+op for k in ['simple','typical','response','large','varied']] if op in ["enc","dec"] else [op+"-"+str(n) for n in (256,4096,16384)]
 samples=sorted(score(keys,[v*9+random.randrange(9) for v in range(3) for _ in range(9)]) for _ in range(3000))
 print(op,'%.3fx [%.3f, %.3f]'%(score(keys,range(27)),samples[75],samples[2924]),'VMs',*[round(score(keys,range(v*9,v*9+9)),2) for v in range(3)])
print("case impl us MAD ops/s p99_call_us reductions last_minor_gcs heap_B retained_B wire_B wire/raw blocked speedup")
for k,impl in data:
 t=med(k,impl,6)
 mad=st.median(abs(r[6]-t) for r in data[k,impl])
 print(k,impl,'%.4f %.4f %d %.3f %.1f %d %d %d %.2f %.3f %.3f'%(t,mad,1e6/t,sorted(tails[k,impl])[299],*[med(k,impl,i) for i in (7,8,9,10,3)],med(k,impl,3)/med(k,impl,4),med(k,impl,5)),('%.2fx'%(med(k,'erl',6)/t) if impl=='qp' and (k,'erl') in data else '-'))
