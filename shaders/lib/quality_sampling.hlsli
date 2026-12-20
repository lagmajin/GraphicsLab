// Temporal interlacing (Ahmed et al., Z++, eq. 3/5), 2D fixed-size blocks.
// Use a separate nested permutation for each sampling domain.
uint zSpread(uint x) {
  x=(x|(x<<8))&0x00ff00ffu;
  x=(x|(x<<4))&0x0f0f0f0fu;
  x=(x|(x<<2))&0x33333333u;
  return (x|(x<<1))&0x55555555u;
}
float2 temporalZ(uint2 p, uint f, uint s, uint count, uint domain) {
  uint shift=uint(firstbithigh(count));
  uint key=hash(RESEARCH_SEED ^ domain);
  uint morton=zSpread(p.x)|(zSpread(p.y)<<1);
  uint order=0;
  // Per-parent random affine permutation of the four children.
  [loop] for(uint j=0;j<32;j+=2) {
    uint digit=(morton>>j)&3;
    uint perm=hash(key^(morton>>j>>2)^hash(j));
    order|=((digit*(1u|(perm>>2))+perm)&3)<<j;
  }
  uint mask=f^((f&0xaaaaaaaau)<<1);
  uint index=((order^mask)<<shift)|s;
  key=hash(key^((order^mask)>>(31-shift)>>1));
  uint2 b=uint2(reversebits(index),0);
  uint v=0x80000000u;
  [loop] while(index!=0) {
    if(index&1) b.y^=v;
    v^=v>>1;
    index>>=1;
  }
  b^=uint2(hash(key^0xa511e9b3u),hash(key^0x372bc41fu));
  return float2(b>>8)*(1.0/16777216.0);
}
