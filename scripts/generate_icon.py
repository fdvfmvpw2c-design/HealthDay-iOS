"""Generate the app's original vector-style icon using only Python's standard library."""
from pathlib import Path
import json
import math
import struct
import zlib

root = Path(__file__).resolve().parents[1] / "Sources" / "Assets.xcassets"
folder = root / "AppIcon.appiconset"
folder.mkdir(parents=True, exist_ok=True)
(root / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}), encoding="utf-8")
line = [(0.19, .52), (.35, .52), (.42, .34), (.53, .68), (.62, .46), (.68, .52), (.81, .52)]

def distance(x, y, a, b):
    dx, dy = b[0]-a[0], b[1]-a[1]
    t = max(0, min(1, ((x-a[0])*dx + (y-a[1])*dy)/(dx*dx+dy*dy)))
    return math.hypot(x-a[0]-t*dx, y-a[1]-t*dy)

def png(size):
    rows = bytearray()
    for y in range(size):
        rows.append(0)
        for x in range(size):
            u, v = (x+.5)/size, (y+.5)/size
            light = max(0, 1-math.hypot(u-.25, v-.2)/1.2)
            color = [int(5+13*light), int(91+76*light), int(109+65*light)]
            d = min(distance(u,v,a,b) for a,b in zip(line,line[1:]))
            alpha = max(0, min(1, (.018-d)*size + .5))
            rows.extend(int(c*(1-alpha)+255*alpha) for c in color)
    def chunk(name, data):
        return struct.pack('>I',len(data))+name+data+struct.pack('>I',zlib.crc32(name+data)&0xffffffff)
    return b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',size,size,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(rows,9))+chunk(b'IEND',b'')

images=[]
for points in [20,29,40,60]:
    for scale in [2,3]:
        name=f'icon-{points}@{scale}x.png'
        (folder/name).write_bytes(png(points*scale))
        images.append({"idiom":"iphone","size":f"{points}x{points}","scale":f"{scale}x","filename":name})
(folder/'icon-1024.png').write_bytes(png(1024))
images.append({"idiom":"ios-marketing","size":"1024x1024","scale":"1x","filename":"icon-1024.png"})
(folder/'Contents.json').write_text(json.dumps({"images":images,"info":{"author":"xcode","version":1}},indent=2),encoding='utf-8')
print('Created original opaque app icon and iPhone asset catalog.')
