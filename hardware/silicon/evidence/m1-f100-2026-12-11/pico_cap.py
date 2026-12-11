# one-off: sigrok-pico digital capture, D0..D3 (= GP2..GP5), analog off; prints raw-byte stats
import os, sys, time, tty, collections
fd = os.open(sys.argv[1], os.O_RDWR | os.O_NOCTTY); tty.setraw(fd); os.set_blocking(fd, False)
def rx(t):
    end=time.time()+t; out=b""
    while time.time()<end:
        try:
            c=os.read(fd,65536)
            if c: out+=c; end=max(end,time.time()+0.3)
        except BlockingIOError: time.sleep(0.01)
    return out
def cmd(s):
    os.write(fd,s.encode()); r=rx(0.3); print(repr(s),"->",r); return r
os.write(fd,b"*"); time.sleep(0.2); rx(0.2)
cmd("i\n")
for a in range(3): cmd(f"A0{a}\n")
for d in range(21): cmd(f"D{1 if d<4 else 0}{d}\n")
cmd(f"R{sys.argv[2]}\n"); cmd(f"L{sys.argv[3]}\n")
os.write(fd,b"F\n"); data=rx(4.0)
print("bytes",len(data))
open(sys.argv[4],"wb").write(data)
data=data.split(b"$")[0]; print("trailer-stripped",len(data)); run=0;cur=None;cnt=collections.Counter();edges=[0]*4
for b in data:
    if b&0x80:
        v=b&0x7f
        if cur is not None:
            for k in range(4): edges[k]+=((v^cur)>>k)&1
        cur=v; cnt[v]+=1
    elif 48<=b<=79: cnt[cur]+=b-48
    elif 80<=b<=127: cnt[cur]+=(b-79)*32
tot=sum(cnt.values()); print("units",tot,"edges D2..D5",edges)
for k in range(4): print(f"D{k+2} high fraction", round(sum(c for v,c in cnt.items() if v>>k&1)/tot,4))
