import re,sys
from collections import defaultdict
on=False;T=defaultdict(lambda:[0,0,0]);S=defaultdict(lambda:[0,0,0]);n=0
for l in open(sys.argv[1],errors='replace'):
    if re.search(r'\(1[67]\d{3} textures',l): on=True
    if on and l.startswith('[t1-times]'):
        n+=1;h,_,t=l.split('cpu ms):')[1].partition('|')
        for D,x in ((T,h),(S,t)):
            for k,c,w,p in re.findall(r'(\S+?)=(\d+)x/(\d+)/(\d+)',x):
                for i,v in enumerate((c,w,p)):D[k][i]+=int(v)
print(n,'windows; step count wall_s cpu_s ms/call')
for D,m in ((T,13),(S,8)):
    for k,(c,w,p) in sorted(D.items(),key=lambda x:-x[1][1])[:m]: print(f'{k:34}{c:9}{w/1000:9.1f}{p/1000:9.1f}{w/max(c,1):9.2f}')
