# one-off: decode sigrok binary output (3 bytes/sample, little-endian), per-bit stats over the low 24 bits
import sys
for f in sys.argv[1:]:
    d=open(f,"rb").read(); n=len(d)//3
    hi=[0]*24; ed=[0]*24; prev=None
    for i in range(n):
        v=int.from_bytes(d[3*i:3*i+3],"little")
        for k in range(24):
            b=(v>>k)&1; hi[k]+=b
            if prev is not None and b!=((prev>>k)&1): ed[k]+=1
        prev=v
    act=[(k,round(hi[k]/n,4),ed[k]) for k in range(24) if hi[k] or ed[k]]
    print(f, "samples",n, "active bits (bit,highfrac,edges):",act)
