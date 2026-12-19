// High-resolution 3D MLS-MPM snow (Stomakhin et al. 2013).
// Unit grid spacing, 8 particles per cell (mass 1/8, density 1).
// Stored elastic F_e is clamped by SVD; J_p drives compression hardening
// and tension softening through mu = mu0 exp(xi (1 - J_p)).
struct Particle {
    x: vec4f,       // position xyz, jp = det(F_p) in w
    v: vec4f,       // velocity xyz
    C: mat3x3f,     // APIC affine velocity
    F: mat3x3f,     // elastic deformation gradient F_e
}
struct Node { mass: atomic<i32>, px: atomic<i32>, py: atomic<i32>, pz: atomic<i32> }
@group(0) @binding(0) var<storage,read_write> particles: array<Particle>;
@group(0) @binding(1) var<storage,read_write> grid: array<Node>;
@group(0) @binding(2) var<storage,read_write> velocity: array<vec4f>;
@group(0) @binding(3) var<uniform> count: u32;
@group(0) @binding(4) var<uniform> clock: vec4f;

override cfg_mu: f32 = 1.0;
override cfg_lambda: f32 = 2.0;
override cfg_compression: f32 = 0.06;
override cfg_tension: f32 = 0.02;
override cfg_hardening: f32 = 6.0;
override cfg_floor: f32 = 0.65;
override cfg_gravity: f32 = 0.018;
// Sphere obstacle. Radius 0 disables it. The base center is (x, y, z).
// If obs_move or obs_omega is nonzero, the center moves along x by
// obs_move * sin(obs_omega * t) and the sphere rolls without slip
// (angular velocity about z = -vx / r), so the contact point with the floor
// has zero velocity. Set by the uniform clock (x = time per substep).
override cfg_obs_x: f32 = 0.0;
override cfg_obs_y: f32 = 0.0;
override cfg_obs_z: f32 = 0.0;
override cfg_obs_r: f32 = 0.0;
override cfg_obs_move: f32 = 0.0;
override cfg_obs_omega: f32 = 0.0;

const GX: u32 = 96u;
const GY: u32 = 80u;
const GZ: u32 = 96u;
const NODES: u32 = 737280u;
const FLOOR: u32 = 3u;
const dt = 0.125;
const scale = 65536.0;
// 8 particles per cell with particle mass 1/8.
const massScale = 8192.0;
const identity = mat3x3f(vec3f(1,0,0),vec3f(0,1,0),vec3f(0,0,1));

fn sphereCenter(t: f32) -> vec3f {
    return vec3f(cfg_obs_x + cfg_obs_move*sin(cfg_obs_omega*t), cfg_obs_y, cfg_obs_z);
}
fn sphereVel(t: f32, p: vec3f, c: vec3f) -> vec3f {
    let vcx = cfg_obs_move*cfg_obs_omega*cos(cfg_obs_omega*t);
    let spin = vec3f(0.0, 0.0, -vcx/max(cfg_obs_r, 1e-3));
    return vec3f(vcx, 0.0, 0.0) + cross(spin, p - c);
}

fn weights(x: f32) -> vec3f {
    let a = 1.5-x;
    let b = x-0.5;
    return vec3f(0.5*a*a,0.75-(x-1)*(x-1),0.5*b*b);
}
fn det3(m: mat3x3f) -> f32 {
    return dot(m[0], cross(m[1], m[2]));
}
fn inv3(m: mat3x3f) -> mat3x3f {
    let c0 = cross(m[1], m[2]);
    let c1 = cross(m[2], m[0]);
    let c2 = cross(m[0], m[1]);
    let invdet = 1.0 / det3(m);
    return mat3x3f(
        vec3f(c0.x,c1.x,c2.x),
        vec3f(c0.y,c1.y,c2.y),
        vec3f(c0.z,c1.z,c2.z)
    ) * invdet;
}
// Newton polar iteration R <- (R + R^-T) / 2. The trial gradient is close
// to a rotation, so five iterations are ample.
fn polarRotation(F: mat3x3f) -> mat3x3f {
    var R = F;
    for (var i=0; i<5; i++) {
        R = 0.5*(R + transpose(inv3(R)));
    }
    return R;
}
fn symIndex(i0: i32, j0: i32) -> i32 {
    var i = i0;
    var j = j0;
    if (i > j) { let t = i; i = j; j = t; }
    if (i == 0) { return select(3, 4, j == 2); }
    return 5;
}
struct Eigen { val: vec3f, vec: mat3x3f };
// Jacobi eigen decomposition of a symmetric 3x3 matrix. Eigenvalues are
// returned in val; columns of vec are the eigenvectors.
fn eigenSym3(S: mat3x3f) -> Eigen {
    var a = array<f32,6>(S[0].x,S[1].y,S[2].z,S[0].y,S[0].z,S[1].z);
    var v = array<vec3f,3>(vec3f(1,0,0),vec3f(0,1,0),vec3f(0,0,1));
    for (var sweep=0; sweep<5; sweep++) {
        for (var pair=0; pair<3; pair++) {
            var p = 0; var q = 1; var k = 3;
            if (pair == 1) { p = 0; q = 2; k = 4; }
            if (pair == 2) { p = 1; q = 2; k = 5; }
            let apq = a[k];
            if (abs(apq) > 1e-8) {
                let app = a[p];
                let aqq = a[q];
                let theta = (aqq-app)/(2.0*apq);
                var t = 1.0;
                if (abs(theta) > 1e-12) {
                    t = sign(theta)/(abs(theta)+sqrt(1.0+theta*theta));
                }
                let c = inverseSqrt(1.0+t*t);
                let s = t*c;
                a[p] = c*c*app - 2.0*s*c*apq + s*s*aqq;
                a[q] = s*s*app + 2.0*s*c*apq + c*c*aqq;
                a[k] = 0.0;
                let r = 3-p-q;
                let kp = symIndex(r,p);
                let kq = symIndex(r,q);
                let arp = a[kp];
                let arq = a[kq];
                a[kp] = c*arp - s*arq;
                a[kq] = s*arp + c*arq;
                let vp = v[p];
                let vq = v[q];
                v[p] = c*vp - s*vq;
                v[q] = s*vp + c*vq;
            }
        }
    }
    return Eigen(vec3f(a[0],a[1],a[2]), mat3x3f(v[0],v[1],v[2]));
}
struct SnowStress { Fe: mat3x3f, stress: mat3x3f, jp: f32 };
fn snowStress(F: mat3x3f, jpOld: f32) -> SnowStress {
    var Ft = F;
    let det = det3(F);
    if (det < 0.05) { Ft = identity; }
    let R = polarRotation(Ft);
    let S = 0.5*(transpose(R)*Ft + transpose(Ft)*R);
    let e = eigenSym3(S);
    let v0 = e.vec[0]; let v1 = e.vec[1]; let v2 = e.vec[2];
    let sc0 = clamp(e.val.x, 1.0-cfg_compression, 1.0+cfg_tension);
    let sc1 = clamp(e.val.y, 1.0-cfg_compression, 1.0+cfg_tension);
    let sc2 = clamp(e.val.z, 1.0-cfg_compression, 1.0+cfg_tension);
    let J = sc0*sc1*sc2;
    let detFt = max(det3(Ft), 1e-4);
    let jp = clamp(jpOld*detFt/max(J,1e-4), 0.2, 5.0);
    let hard = exp(clamp(cfg_hardening*(1.0-jp), -1.5, 1.5));
    let mu = cfg_mu*hard;
    let lam = cfg_lambda*hard;
    let u0 = R*v0; let u1 = R*v1; let u2 = R*v2;
    let Fe = mat3x3f(
        u0*(sc0*v0.x) + u1*(sc1*v1.x) + u2*(sc2*v2.x),
        u0*(sc0*v0.y) + u1*(sc1*v1.y) + u2*(sc2*v2.y),
        u0*(sc0*v0.z) + u1*(sc1*v1.z) + u2*(sc2*v2.z)
    );
    let q0 = 2.0*mu*sc0*(sc0-1.0) + lam*(J-1.0)*J;
    let q1 = 2.0*mu*sc1*(sc1-1.0) + lam*(J-1.0)*J;
    let q2 = 2.0*mu*sc2*(sc2-1.0) + lam*(J-1.0)*J;
    let stress = mat3x3f(
        q0*u0*u0.x + q1*u1*u1.x + q2*u2*u2.x,
        q0*u0*u0.y + q1*u1*u1.y + q2*u2*u2.y,
        q0*u0*u0.z + q1*u1*u1.z + q2*u2*u2.z
    );
    return SnowStress(Fe, stress, jp);
}

@compute @workgroup_size(64)
fn scatter(@builtin(global_invocation_id) id: vec3u) {
    if id.x >= count { return; }
    let p = particles[id.x];
    let F = (identity + p.C*dt)*p.F;
    let snow = snowStress(F, p.x.w);
    particles[id.x].F = snow.Fe;
    particles[id.x].x.w = snow.jp;
    let affine = p.C - snow.stress*(4.0*dt);
    let base = floor(p.x.xyz-0.5);
    let w = p.x.xyz-base;
    let wx = weights(w.x);
    let wy = weights(w.y);
    let wz = weights(w.z);
    for (var k=0; k<3; k++) {
        for (var j=0; j<3; j++) {
            for (var i=0; i<3; i++) {
                let off = vec3f(f32(i),f32(j),f32(k));
                let n = vec3u(base+off);
                let idx = n.x + GX*(n.y + GY*n.z);
                let weight = wx[i]*wy[j]*wz[k];
                let mass = i32(round(massScale*weight));
                let mv = vec3i(round(f32(mass)*(p.v.xyz+affine*(off-w))));
                atomicAdd(&grid[idx].mass, mass);
                atomicAdd(&grid[idx].px, mv.x);
                atomicAdd(&grid[idx].py, mv.y);
                atomicAdd(&grid[idx].pz, mv.z);
            }
        }
    }
}

@compute @workgroup_size(64)
fn solve(@builtin(global_invocation_id) id: vec3u) {
    let k = id.x;
    let m = atomicLoad(&grid[k].mass);
    velocity[k] = vec4f(0);
    if m == 0 { return; }
    var v = vec3f(f32(atomicLoad(&grid[k].px)),f32(atomicLoad(&grid[k].py)),
                  f32(atomicLoad(&grid[k].pz)))/f32(m);
    v.y -= dt*cfg_gravity;
    let x = k % GX;
    let y = (k / GX) % GY;
    let z = k / (GX*GY);
    if (y <= FLOOR && v.y < 0) {
        let tangent = vec2f(v.x,v.z);
        let speed = length(tangent);
        if (speed > 1e-8) {
            let f = max(0.0, 1.0 + cfg_floor*v.y/speed);
            v.x = tangent.x*f;
            v.z = tangent.y*f;
        } else {
            v.x = 0; v.z = 0;
        }
        v.y = 0;
    }
    if (cfg_obs_r > 0.0) {
        let t = clock.x;
        let c = sphereCenter(t);
        let p = vec3f(f32(x), f32(y), f32(z));
        if (length(p - c) < cfg_obs_r) { v = sphereVel(t, p, c); }
    }
    if (x <= 2u || x >= GX-3u || z <= 2u || z >= GZ-3u || y >= GY-3u) {
        v = vec3f(0);
    }
    let speed = length(v);
    if (speed > 2.6) { v *= 2.6/speed; }
    velocity[k] = vec4f(v,0);
}

@compute @workgroup_size(64)
fn gather(@builtin(global_invocation_id) id: vec3u) {
    if id.x >= count { return; }
    let x = particles[id.x].x.xyz;
    let base = floor(x-0.5);
    let w = x-base;
    let wx = weights(w.x);
    let wy = weights(w.y);
    let wz = weights(w.z);
    var v = vec3f(0);
    var C = mat3x3f();
    for (var k=0; k<3; k++) {
        for (var j=0; j<3; j++) {
            for (var i=0; i<3; i++) {
                let off = vec3f(f32(i),f32(j),f32(k));
                let n = vec3u(base+off);
                let idx = n.x + GX*(n.y + GY*n.z);
                let weight = wx[i]*wy[j]*wz[k];
                let u = velocity[idx].xyz*weight;
                let d = off-w;
                v += u;
                C += mat3x3f(u*d.x,u*d.y,u*d.z)*4.0;
            }
        }
    }
    var next = clamp(x + v*dt, vec3f(2.0,f32(FLOOR),2.0), vec3f(f32(GX-3u),f32(GY-3u),f32(GZ-3u)));
    if (cfg_obs_r > 0.0) {
        let t = clock.x;
        let c = sphereCenter(t);
        let d = next - c;
        let dist = length(d);
        if (dist < cfg_obs_r) {
            let n = d / max(dist, 1e-4);
            next = c + n*cfg_obs_r;
            // Keep only the outward normal velocity relative to the surface.
            let vs = sphereVel(t, next, c);
            let vn = dot(v - vs, n);
            if (vn < 0.0) { v -= n*vn; }
        }
    }
    particles[id.x].v = vec4f(v,0);
    particles[id.x].C = C;
    particles[id.x].x = vec4f(next, particles[id.x].x.w);
}
