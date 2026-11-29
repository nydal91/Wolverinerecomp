import re,sys
# gameplay windows: [draws] lines after the first 17k-texture build
for f in sys.argv[1:]:
    on=False;n=ms=bind=look=res=b=bn=0;w=0
    for l in open(f,errors='replace'):
        if re.search(r'\(1[67]\d{3} textures',l) or (l.startswith('[draws]') and int(l.split()[1])>=700): on=True
        if on and l.startswith('[draws]'):
            g=lambda p:float(re.search(p,l).group(1))
            c=g(r'^\[draws\] (\d+) draws'); 
            x=re.search(r'build (\d+) \((\d+)\)',l)
            w+=1;n+=c;ms+=c*g(r'recorded avg (\d+) us')/1000
            look+=g(r' lookup=([\d.]+)ms');res+=g(r'resources=([\d.]+)ms');bind+=g(r'bindings ([\d.]+)')
            b+=int(x[1])*int(x[2])/1000;bn+=int(x[2])
    print(f,'windows',w,'draws',n,'| per draw ms',round(ms/max(n,1),2),'lookup',round(look/max(n,1),2),'bindings',round(bind/max(n,1),2),'| build avg ms',round(b/max(bn,1),2),'n',bn)
