import re,sys
# Sums every "name=Xms" phase and the "(bindings, upload, descriptors, other)" split over gameplay [draws] windows.
for f in sys.argv[1:]:
    on=False;tot={};n=0;w=0
    for l in open(f,errors='replace'):
        if re.search(r'\(1[67]\d{3} textures',l) or (l.startswith('[draws]') and int(l.split()[1])>=700): on=True
        if not(on and l.startswith('[draws]')): continue
        w+=1;n+=int(re.search(r'^\[draws\] (\d+)',l)[1])
        for k,v in re.findall(r' (\w+)=([\d.]+)ms',l): tot[k]=tot.get(k,0)+float(v)
        m=re.search(r'\(bindings ([\d.]+), upload ([\d.]+), descriptors ([\d.]+), other ([\d.]+)',l)
        for k,v in zip(('res.bindings','res.upload','res.descriptors','res.other'),m.groups()): tot[k]=tot.get(k,0)+float(v)
        m=re.search(r'hook waits inside draws ([\d.]+) ms',l); tot['hookwaits']=tot.get('hookwaits',0)+float(m[1])
    print(f,'windows',w,'draws',n)
    for k,v in sorted(tot.items(),key=lambda x:-x[1]): print(f'  {k:16s} {v/1000:9.1f} s  {v/max(n,1):7.3f} ms/draw')
