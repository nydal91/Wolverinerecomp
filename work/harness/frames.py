import re,sys
for f in sys.argv[1:]:
    t=0;on=False;pts=[]
    for l in open(f,errors='replace'):
        if re.search(r'\(1[67]\d{3} textures',l) or (l.startswith('[draws]') and int(l.split()[1])>=700): on=True
        m=re.match(r'\[gpu\] worker at (\d+) s',l)
        if m: t=int(m[1])
        m=re.match(r'\[texture-cache\] \(10 s\).*frame (\d+)',l)
        if m and on and t:
            fr=int(m[1])
            if not pts or pts[-1][1]!=fr: pts.append((t,fr))
    print(f,'first',pts[0],'last',pts[-1]); d=[(b[0]-a[0])/(b[1]-a[1]) for a,b in zip(pts,pts[1:])]
    d2=d[1:]; print(' s/frame per step',[round(x) for x in d2],' mean after first step',round((pts[-1][0]-pts[1][0])/(pts[-1][1]-pts[1][1]),1))
