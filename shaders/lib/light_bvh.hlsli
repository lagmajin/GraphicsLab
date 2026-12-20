// A smooth distance bound avoids singularities inside a cluster. The
// orientation floor preserves backlighting and guards normal-map changes.
float lightScore(GenBvhNodeData node, float3 p, float3 n) {
  float3 halfSize = .5*(node.bmax.xyz-node.bmin.xyz);
  float3 v = node.bmin.xyz+halfSize-p;
  float radius2 = dot(halfSize,halfSize);
  float d2 = max(dot(v,v)+radius2,1e-4);
  float facing = saturate((dot(n,v)+sqrt(radius2))*rsqrt(d2));
#ifdef STABLE_DI
  // An elongated cluster can contain a nearby light even when its centroid
  // is far away. Interpolate squared distance with the nearest box bound.
  float3 nearest=max(abs(v)-halfSize,0);
  float near2=max(dot(nearest,nearest),1e-4);
  d2=sqrt(d2*max(near2,.04*d2));
#endif
  return node.bmin.w*(.08+.92*facing)/d2;
}

// Remap the same stratified variate after each binary decision.
uint sampleLightTree(uint node, float u, float3 p, float3 n, out float pmf) {
  pmf = 1;
#ifdef STABLE_DI
  float guided=1;
  float leaves=g_sceneBvh[node].links.w;
#endif
  GenBvhNodeData current = g_sceneBvh[node];
  [loop] while (current.links.w > 1) {
    GenBvhNodeData a = g_sceneBvh[current.links.x];
    GenBvhNodeData b = g_sceneBvh[current.links.y];
    float left = lightScore(a,p,n), right = lightScore(b,p,n);
    float split = left+right > 0 ? clamp(left/(left+right),.025,.975) : .5;
#ifdef STABLE_DI
    // Conditional probabilities of a global 95:5 tree/uniform mixture.
    float guidedLeft=guided*split;
    split=(.95*guidedLeft+.05*a.links.w/leaves)/(.95*guided+.05*current.links.w/leaves);
    guided=u<split ? guidedLeft : guided-guidedLeft;
#endif
    bool first = u < split;
    float prob = first ? split : 1-split;
    pmf *= prob;
    u = saturate((first ? u : u-split)/prob);
    node = first ? current.links.x : current.links.y;
    if (first) current = a;
    else current = b;
  }
  return node;
}
