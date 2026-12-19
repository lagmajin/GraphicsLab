// 2D MLS-MPM snow. Unit grid spacing, unit particle mass and reference
// density. Matrices are column-major. The quadratic B-spline moment inverse
// is 4 I. B stores the elastic deformation gradient F_e.
struct Particle {
    x: vec2f, v: vec2f,
    C: mat2x2f, // APIC affine velocity
    B: mat2x2f, // elastic deformation gradient F_e
}
struct Node { mass: atomic<i32>, px: atomic<i32>, py: atomic<i32> }
@group(0) @binding(0) var<storage,read_write> particles: array<Particle>;
@group(0) @binding(1) var<storage,read_write> grid: array<Node>;
@group(0) @binding(2) var<storage,read_write> velocity: array<vec2f>;
@group(0) @binding(3) var<uniform> count: u32;

override cfg_mu: f32 = 20.0;
override cfg_lambda: f32 = 40.0;
override cfg_compression: f32 = 0.025;
override cfg_tension: f32 = 0.0075;
override cfg_floor: f32 = 0.8;
override cfg_gravity: f32 = 0.018;
override cfg_radius: f32 = 0.0;
const dome = vec2f(120,3);
const dt = 0.125;
const scale = 65536.0;
const identity = mat2x2f(vec2f(1,0),vec2f(0,1));
fn weights(x: f32) -> vec3f {
    let a = 1.5-x;
    let b = x-0.5;
    return vec3f(0.5*a*a,0.75-(x-1)*(x-1),0.5*b*b);
}
fn rot(a: f32) -> mat2x2f {
    let c = cos(a);
    let s = sin(a);
    return mat2x2f(vec2f(c,s),vec2f(-s,c));
}
fn diag2(a: f32, b: f32) -> mat2x2f {
    return mat2x2f(vec2f(a,0),vec2f(0,b));
}

// Fixed corotated snow (Stomakhin et al. 2013). Polar decomposition
// F = R S, then S = V diag(s) V^T. Clamp singular values to the
// compression/tension limits for plastic flow, and return the elastic
// deformation gradient, its rotation and the symmetric P F^T stress.
struct SnowStress {
    Fe: mat2x2f,
    stress: mat2x2f,
};
fn snowStress(F: mat2x2f) -> SnowStress {
    let det = F[0].x*F[1].y - F[0].y*F[1].x;
    var Ft = F;
    if (det < 0.05) { Ft = identity; }
    let theta = atan2(Ft[0].y - Ft[1].x, Ft[0].x + Ft[1].y);
    let R = rot(theta);
    let S = transpose(R) * Ft;
    let sp = S[0].x;
    let sq = S[0].y;
    let sr = S[1].y;
    let mean = 0.5*(sp+sr);
    let diff = 0.5*(sp-sr);
    let rad = sqrt(diff*diff + sq*sq);
    let s1 = mean + rad;
    let s2 = mean - rad;
    let phi = 0.5*atan2(2.0*sq, sp - sr);
    let V = rot(phi);
    let U = R * V;
    let sc1 = clamp(s1, 1.0 - cfg_compression, 1.0 + cfg_tension);
    let sc2 = clamp(s2, 1.0 - cfg_compression, 1.0 + cfg_tension);
    let Fe = U * diag2(sc1, sc2) * transpose(V);
    let J = sc1*sc2;
    let p1 = 2.0*cfg_mu*(sc1 - 1.0) + cfg_lambda*(J - 1.0)*J/sc1;
    let p2 = 2.0*cfg_mu*(sc2 - 1.0) + cfg_lambda*(J - 1.0)*J/sc2;
    let stress = U * diag2(p1*sc1, p2*sc2) * transpose(U);
    return SnowStress(Fe, stress);
}

@compute @workgroup_size(64)
fn scatter(@builtin(global_invocation_id) id: vec3u) {
    if id.x >= count { return; }
    let p = particles[id.x];
    let F = (identity + p.C*dt) * p.B;
    let snow = snowStress(F);
    particles[id.x].B = snow.Fe;
    let affine = p.C - snow.stress*(4.0*dt);
    let base = floor(p.x-0.5);
    let w = p.x-base;
    let wx = weights(w.x);
    let wy = weights(w.y);
    for(var j=0;j<3;j++) {
        for(var i=0;i<3;i++) {
            let off = vec2f(f32(i),f32(j));
            let n = vec2u(base+off);
            let k = n.x+240u*n.y;
            let mass = i32(round(scale*wx[i]*wy[j]));
            let mv = vec2i(round(f32(mass)*(p.v+affine*(off-w))));
            atomicAdd(&grid[k].mass,mass);
            atomicAdd(&grid[k].px,mv.x);
            atomicAdd(&grid[k].py,mv.y);
        }
    }
}

@compute @workgroup_size(64)
fn solve(@builtin(global_invocation_id) id: vec3u) {
    let k = id.x;
    let m = atomicLoad(&grid[k].mass);
    velocity[k] = vec2f(0);
    if m == 0 { return; }
    var v = vec2f(f32(atomicLoad(&grid[k].px)),f32(atomicLoad(&grid[k].py)))/f32(m);
    v.y -= dt*cfg_gravity;
    if k/240u <= 3u && v.y < 0 {
        v.x = sign(v.x)*max(0,abs(v.x)+cfg_floor*v.y);
        v.y = 0;
    }
    if k%240u <= 2u || k%240u >= 237u { v.x = 0; }
    let offset = vec2f(f32(k%240u), f32(k/240u))-dome;
    if cfg_radius > 0 && length(offset) <= cfg_radius+0.5 {
        let normal = offset/max(0.001,length(offset));
        let inward = min(dot(v,normal),0);
        v -= inward*normal;
        v *= max(0,1+cfg_floor*0.35*inward/max(length(v),0.001));
    }
    velocity[k] = v*min(1,2.6/max(length(v),0.001));
}

@compute @workgroup_size(64)
fn gather(@builtin(global_invocation_id) id: vec3u) {
    if id.x >= count { return; }
    let x = particles[id.x].x;
    let base = floor(x-0.5);
    let w = x-base;
    let wx = weights(w.x);
    let wy = weights(w.y);
    var v = vec2f(0);
    var C = mat2x2f();
    for(var j=0;j<3;j++) {
        for(var i=0;i<3;i++) {
            let off = vec2f(f32(i),f32(j));
            let n = vec2u(base+off);
            let k = n.x+240u*n.y;
            let weight = wx[i]*wy[j];
            let u = velocity[k]*weight;
            let d = off-w;
            v += u;
            C += mat2x2f(u*d.x,u*d.y)*4;
        }
    }
    var next = clamp(x+v*dt,vec2f(2,3),vec2f(237,109));
    let delta = next-dome;
    if length(delta) < cfg_radius {
        let normal = delta/max(length(delta),0.001);
        next = dome+normal*cfg_radius;
        v -= normal*min(dot(v,normal),0);
    }
    particles[id.x].v = v;
    particles[id.x].C = C;
    particles[id.x].x = next;
}
