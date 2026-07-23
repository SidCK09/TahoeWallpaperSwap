#!/usr/bin/env python3
"""Graft Apple's temporal-scalability sample-group metadata onto an Apple-muxed MOV.

- clones sgpd 'tscl' (5 layer descriptions) and sgpd 'tsas' verbatim from a donor file
- adds sbgp tables mapping every sample to group 1 (base layer)
- patches hvcC numTemporalLayers 1 -> 5 in place
Safe because moov sits after mdat: chunk offsets never move.
"""
import struct, sys

SRC, DONOR, DST = sys.argv[1], sys.argv[2], sys.argv[3]

def atoms(buf, start, end):
    o = start
    while o < end - 8:
        sz, typ = struct.unpack(">I4s", buf[o:o+8])
        hdr = 8
        if sz == 1:
            sz = struct.unpack(">Q", buf[o+8:o+16])[0]; hdr = 16
        if sz < 8: break
        yield typ, o, sz, hdr
        o += sz

def find(buf, start, end, path):
    typ = path[0]
    for t, o, sz, hdr in atoms(buf, start, end):
        if t == typ:
            if len(path) == 1: return o, sz, hdr
            return find(buf, o+hdr, o+sz, path[1:])
    raise KeyError(path)

data = bytearray(open(SRC, "rb").read())
donor = open(DONOR, "rb").read()

# --- sanity: moov must come after mdat so growing it can't break chunk offsets
tops = [(t, o, sz) for t, o, sz, _ in atoms(data, 0, len(data))]
order = [t for t, _, _ in tops]
assert order.index(b"moov") > order.index(b"mdat"), f"moov not last: {order}"
moov_off, moov_sz = next((o, sz) for t, o, sz in tops if t == b"moov")

# --- donor sgpd atoms (verbatim)
d_stbl_off, d_stbl_sz, d_hdr = find(donor, 0, len(donor), [b"moov", b"trak", b"mdia", b"minf", b"stbl"])
sgpds = [donor[o:o+sz] for t, o, sz, _ in atoms(donor, d_stbl_off+d_hdr, d_stbl_off+d_stbl_sz) if t == b"sgpd"]
assert len(sgpds) == 2, f"expected 2 donor sgpd atoms, got {len(sgpds)}"

# --- our stbl and sample count
stbl_off, stbl_sz, s_hdr = find(data, moov_off, moov_off+moov_sz, [b"moov", b"trak", b"mdia", b"minf", b"stbl"])
stsz_off, stsz_sz, _ = find(data, stbl_off+s_hdr, stbl_off+stbl_sz, [b"stsz"])
sample_count = struct.unpack(">I", data[stsz_off+16:stsz_off+20])[0]
print(f"samples: {sample_count}")

def sbgp(grouping, n):
    body = struct.pack(">I4sI", 0, grouping, 1) + struct.pack(">II", n, 1)
    return struct.pack(">I4s", 8+len(body), b"sbgp") + body

inserts = sgpds[0] + sbgp(b"tscl", sample_count) + sgpds[1] + sbgp(b"tsas", sample_count)

# --- hvcC in-place bit patch: numTemporalLayers 1 -> 5
stsd_off, stsd_sz, _ = find(data, stbl_off+s_hdr, stbl_off+stbl_sz, [b"stsd"])
hvc1_off, hvc1_sz, _ = find(data, stsd_off+16, stsd_off+stsd_sz, [b"hvc1"])
hvcc_off, hvcc_sz, _ = find(data, hvc1_off+8+78, hvc1_off+hvc1_sz, [b"hvcC"])
b21 = hvcc_off + 8 + 21
old = data[b21]
new = (old & 0b11000011) | (5 << 3)  # keep constantFrameRate + temporalIdNested + lengthSize
data[b21] = new
print(f"hvcC byte21: {old:08b} -> {new:08b} (numTemporalLayers {(old>>3)&7} -> {(new>>3)&7})")

# --- splice atoms at end of stbl, grow all ancestors
delta = len(inserts)
insert_at = stbl_off + stbl_sz
out = bytes(data[:insert_at]) + inserts + bytes(data[insert_at:])
out = bytearray(out)
for path_len in range(1, 6):  # moov, trak, mdia, minf, stbl
    p = [b"moov", b"trak", b"mdia", b"minf", b"stbl"][:path_len]
    o, sz, _ = find(out, 0, len(out), p)
    out[o:o+4] = struct.pack(">I", sz + delta)
open(DST, "wb").write(out)
print(f"wrote {DST} (+{delta} bytes)")
