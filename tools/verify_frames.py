import struct,sys
d=open(sys.argv[1],'rb').read(); i=0; recs=[]
while i+13<=len(d):
    ln=struct.unpack('<I',d[i:i+4])[0]; t=d[i+12]; recs.append((t,d[i+13:i+4+ln])); i+=4+ln
# reassemble: TX writes are whole frames; RX notifies are split in 17-byte-ish chunks with 2-byte handle prefix
buf={}; ok=bad=0
def check(f,tag):
    global ok,bad
    if f[:3]!=bytes.fromhex('a5aaac') or f[-3:]!=bytes.fromhex('c5ccca'): print(tag,"BADFRAME",f.hex()); return
    body=f[4:-3]; x=0
    for b in body: x^=b
    if x==f[3]: ok+=1
    else: bad+=1; print(tag,"CHK MISMATCH",f.hex(),hex(x))
    print(tag, "cmd=%02x"%body[0], "param=%02x"%body[1] if len(body)>1 else "", "data=",body[2:].hex())
rx=b''
for t,p in recs:
    if t not in (2,3) or len(p)<9: continue
    h,l=struct.unpack('<HH',p[:4]); l2,cid=struct.unpack('<HH',p[4:8])
    if cid!=4: continue
    att=p[8:8+l2]; op=att[0]
    if op==0x12 and att[1:3]==b'\x12\x00': check(att[3:],"TX"); rx=b''
    if op==0x1b and att[1:3]==b'\x17\x00':
        rx+=att[3:]
        if rx.endswith(bytes.fromhex('c5ccca')): check(rx,"RX"); rx=b''
print("checksum ok",ok,"bad",bad)
