"""Independent Python model of EraserSegmentIndex, not a Dart execution.
No note data. Synthetic exact broad-phase equality and operation/timing report.
"""
import json, math, random, time
from pathlib import Path
EPS=.0001

def overlaps(a,b):
    # dart:ui Rect.overlaps comparison semantics (incl degenerate rectangles).
    return not (a[2]<=b[0] or b[2]<=a[0] or a[3]<=b[1] or b[3]<=a[1])
def box(a,b):
    return (min(a[0],b[0])-EPS,min(a[1],b[1])-EPS,
            max(a[0],b[0])+EPS,max(a[1],b[1])+EPS)
def union(boxes):
    return (min(b[0] for b in boxes), min(b[1] for b in boxes),
            max(b[2] for b in boxes), max(b[3] for b in boxes))
class Index:
    def __init__(self,path,improved=False):
        self.boxes=[box(p,path[min(i+1,len(path)-1)]) for i,p in enumerate(path)]
        self.improved=improved
        self.root=self.build(list(range(len(path)))) if len(path)>=32 else None
    def build(self,ids):
        b=union([self.boxes[i] for i in ids])
        if len(ids)<=8: return b,ids,None,None
        axis=0 if b[2]-b[0]>=b[3]-b[1] else 1
        ids.sort(key=lambda i: ((self.boxes[i][axis]+self.boxes[i][axis+2])/2,i))
        mid=len(ids)//2
        return b,None,self.build(ids[:mid]),self.build(ids[mid:])
    def query(self,r):
        result=[]; checks=0; abandoned=False
        def scan():
            nonlocal checks
            checks+=len(self.boxes)
            return [i for i,b in enumerate(self.boxes) if overlaps(r,b)]
        if self.root is None: return scan(),checks
        if self.improved:
            b=self.root[0]
            if r[0]<b[0] and r[1]<b[1] and r[2]>b[2] and r[3]>b[3]:
                return list(range(len(self.boxes))),0
        def visit(n):
            nonlocal checks,abandoned
            if abandoned:return
            checks+=1
            if self.improved and checks>max(32,len(self.boxes)//16):
                abandoned=True;return
            if not overlaps(r,n[0]): return
            if n[1] is not None:
                for i in n[1]:
                    checks+=1
                    if overlaps(r,self.boxes[i]):result.append(i)
            else:visit(n[2]);visit(n[3])
        visit(self.root)
        if abandoned or len(result)>len(self.boxes)//4:result=scan()
        else:result.sort()
        return result,checks

def test():
    rng=random.Random(75285); count=0
    paths=[]
    for n in [0,1,2,31,32,33,100,501]:
        paths += [[(rng.uniform(-1e4,1e4),rng.uniform(-1e4,1e4)) for _ in range(n)],
                  [(i*.01,0) for i in range(n)],[(1,1)]*n]
    paths += [[(1e100,1e100)]*40]
    for path in paths:
        for improved in [False,True]:
            ix=Index(path,improved)
            regions=[(-1e6,-1e6,1e6,1e6),(0,0,0,0),(0,EPS,1,1), (1e100,1e100,1e100,1e100),(0,0,2e100,2e100),(0,0,1e100,1e100)]
            for _ in range(100):
                x,y=rng.uniform(-1e4,1e4),rng.uniform(-1e4,1e4)
                regions.append((x,y,x+rng.uniform(0,1e4),y+rng.uniform(0,1e4)))
            for r in regions:
                a,c=ix.query(r);e=[i for i,b in enumerate(ix.boxes) if overlaps(r,b)]
                assert a==e,(path,r,a,e);count+=1
    return count

def benchmark():
    rng=random.Random(929); n=5000; q=300
    scenarios={
      'sparse_straight':([(i*2.,0) for i in range(n)],[(i*27.,-1,i*27.+3,1) for i in range(q)]),
      'full_cover':([(i*2.,0) for i in range(n)],[(-1,-1,10001,1)]*q),
      'dense_crossing':([(rng.uniform(-20,20),rng.uniform(-20,20)) for _ in range(n)],[(-5,-5,5,5)]*q),
      'duplicate_points':([(0,0)]*n,[(-1,-1,1,1)]*q),
      'half_cover':([(i*2.,0) for i in range(n)],[(0,-1,5001,1)]*q),
    }
    out={}
    for name,(p,rs) in scenarios.items():
        report={}
        for mode in ['linear','original','bounded']:
            t=time.perf_counter();ix=Index(p,mode=='bounded');build=time.perf_counter()-t
            t=time.perf_counter();checks=hits=0
            for r in rs:
                if mode=='linear': a=[i for i,b in enumerate(ix.boxes) if overlaps(r,b)];checks+=n
                else:a,c=ix.query(r);checks+=c
                hits+=len(a)
            report[mode]={'query_seconds':round(time.perf_counter()-t,6),'build_seconds':round(build,6) if mode!='linear' else 0,'overlap_checks':checks,'hits':hits}
        assert len({m['hits'] for m in report.values()})==1
        out[name]=report
    return out
if __name__=='__main__':
    report={'scope':'Python model only; synthetic geometry, no Flutter/Dart or app FPS measurement', 'property_cases':test(),'benchmark':benchmark()}
    print(json.dumps(report,indent=2))
