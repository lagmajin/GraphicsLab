// Unit grid spacing, unit particle mass and reference density. Matrices
// are column-major. The quadratic B-spline moment inverse is 4 I.
struct Particle {
    x: vec2f, v: vec2f,
    C: mat2x2f, // APIC affine velocity
    B: mat2x2f, // elastic left Cauchy-Green tensor
}
struct Node { mass: atomic<i32>, px: atomic<i32>, py: atomic<i32> }
@group(0) @binding(0) var<storage,read_write> particles: array<Particle>;
@group(0) @binding(1) var<storage,read_write> grid: array<Node>;
@group(0) @binding(2) var<storage,read_write> velocity: array<vec2f>;
@group(0) @binding(3) var<uniform> count: u32;

const dt = 0.125;
const scale = 65536.0;
const identity = mat2x2f(vec2f(1,0),vec2f(0,1));
fn weights(x: f32) -> vec3f {
    let a = 1.5-x;
    let b = x-0.5;
    return vec3f(0.5*a*a,0.75-(x-1)*(x-1),0.5*b*b);
}

@compute @workgroup_size(64)
fn scatter(@builtin(global_invocation_id) id: vec3u) {
    if id.x >= count { return; }
    let p = particles[id.x];
    let F = identity + p.C*dt;
    let trial = F*p.B*transpose(F);
    // Spectral decomposition in 2D. The deviatoric part has eigenvalues ±r.
    let mean = 0.5*(trial[0].x+trial[1].y);
    let dev = vec2f(trial[0].x-mean,trial[0].y);
    let r = length(dev);
    let axis = mat2x2f(dev,vec2f(dev.y,-dev.x))*(1/max(r,1e-7));
    let eps = 0.5*log(max(vec2f(mean+r,mean-r),vec2f(0.001)));
    // Cohesionless Drucker-Prager return in principal log strain space.
    // No tensile stress. Limit shear by pressure times friction.
    let compression = clamp(-0.5*(eps.x+eps.y),0,0.35);
    let pressure = 40*compression;
    let shear = min(0.5*(eps.x-eps.y),0.61*pressure/20);
    let b = exp(2*(vec2f(shear,-shear)-compression));
    particles[id.x].B = identity*(0.5*(b.x+b.y)) + axis*(0.5*(b.x-b.y));
    let stress = axis*(20*shear)-identity*pressure;
    let affine = p.C-stress*(4*dt);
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
    v.y -= dt*0.018;
    if k/240u <= 3u && v.y < 0 {
        v.x = sign(v.x)*max(0,abs(v.x)+0.8*v.y);
        v.y = 0;
    }
    if k%240u <= 2u || k%240u >= 237u { v.x = 0; }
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
            let u = velocity[n.x+240u*n.y]*(wx[i]*wy[j]);
            let d = off-w;
            v += u;
            C += mat2x2f(u*d.x,u*d.y)*4;
        }
    }
    particles[id.x].v = v;
    particles[id.x].C = C;
    particles[id.x].x = clamp(x+v*dt,vec2f(2,3),vec2f(237,109));
}
