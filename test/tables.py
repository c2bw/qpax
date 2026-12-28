# python3 test/tables.py DIRECTORY_CONTAINING_RFC_TEXTS
import re,sys,pathlib
root=pathlib.Path(sys.argv[1])
rows=[]
for line in (root/'9204').read_text().split('Appendix A.  Static Table')[-1].split('Appendix B.')[0].splitlines():
 if line.startswith('   |'):
  i,n,v=map(str.strip,line.split('|')[1:4])
  if i.isdigit():
   assert int(i)==len(rows)
   rows.append([n,v])
  elif not i:
   rows[-1][1]+= (' ' if rows[-1][1].endswith(';') else '')+v
assert len(rows)==99
codes=re.findall(r'\( *(\d+)\) +\|[01|]+ +([0-9a-f]+) +\[ *(\d+)\]',(root/'7541').read_text())
assert len(codes)==257
for file,data in [('static',rows),('codes',codes)]:
 p=pathlib.Path('lib/qpax/'+file+'.tsv')
 text=''.join('\t'.join(row)+'\n' for row in data)
 if p.exists(): assert p.read_text()==text
 else: p.write_text(text)
