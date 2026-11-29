import re,sys
# Seconds per frame over the first 600/900/1200 s after the level load.
for f in sys.argv[1:]:
    t=0;pts=[]
    for l in open(f,errors='replace'):
        m=re.match(r'\[gpu\] worker at (\d+) s',l)
        if m: t=int(m[1])
        m=re.match(r'\[texture-cache\] \(10 s\).*frame (\d+)',l)
        if m and t and (not pts or pts[-1][1]!=int(m[1])): pts.append((t,int(m[1])))
    # Gameplay starts after the last burst of >= 50 frames (the level load) in the first 900 s.
    start=None
    for a,b in zip(pts,pts[1:]):
        if b[0]<900 and b[1]-a[1]>=50: start=b
    out=[]
    for span in (600,900,1200):
        if start is None or pts[-1][0]<start[0]+span: out.append(f'{span}s: -'); continue
        inside=[p for p in pts if p[0]<=start[0]+span]
        frames=inside[-1][1]-start[1]
        out.append(f'{span}s: {span/max(1,frames):.1f} s/frame ({frames})')
    print(f.split('/')[-2].ljust(9),'start',start,'| after level load:',' | '.join(out))
