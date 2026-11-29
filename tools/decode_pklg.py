import struct, sys, datetime
d = open(sys.argv[1],'rb').read()
i=0; recs=[]
while i+13<=len(d):
    ln=struct.unpack('<I',d[i:i+4])[0]; sec,us=struct.unpack('<II',d[i+4:i+12]); t=d[i+12]; p=d[i+13:i+4+ln]
    recs.append((sec+us/1e6,t,p)); i+=4+ln
print("records",len(recs))
t0=recs[0][0]
names={0x12:'WriteReq',0x52:'WriteCmd',0x13:'WriteRsp',0x1b:'Notify',0x1d:'Indicate',0x0a:'ReadReq',0x0b:'ReadRsp',0x08:'ReadByType',0x09:'ReadByTypeRsp',0x10:'ReadByGroup',0x11:'ReadByGroupRsp',0x01:'Err',0x04:'FindInfo',0x05:'FindInfoRsp',0x03:'MTURsp',0x02:'MTUReq'}
for ts,t,p in recs:
    if t==0xfc: print("TEXT",p.decode(errors='replace')[:100]); continue
    if t in (2,3):
        if len(p)<9: continue
        h,l=struct.unpack('<HH',p[:4]); l2len,cid=struct.unpack('<HH',p[4:8])
        if cid!=4: continue
        att=p[8:8+l2len]; op=att[0]
        print(f"{ts-t0:8.2f} {'TX' if t==2 else 'RX'} h={h&0xfff:03x} {names.get(op,hex(op))} {att[1:].hex()}")
