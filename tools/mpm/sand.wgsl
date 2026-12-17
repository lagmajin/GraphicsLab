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

@group(0) @binding(4) var<storage,read> depth: array<f32>;
@group(0) @binding(5) var<storage,read_write> moisture: array<f32>;

// Coastal mode packs nine independent 12-row transects in the same grid.
// Each particle group stays inside its own stencil-safe interval.
override cfg_coast: bool = false;
override cfg_friction: f32 = 0.61;
override cfg_cohesion: f32 = 0.0;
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

// Implicit mu(I) return, adapted from Dunatunga & Kamrin (2015),
// section 3. Trial shear is 2G times principal deviatoric strain.
fn returnShear(trialShear: f32, pressure: f32, cohesion: f32) -> f32 {
    // Studio calibration for weakly confined surface layers.
    let confinement = smoothstep(0.012,0.14,pressure);
    let limit = mix(0.61,1.0,confinement)*cfg_friction*pressure + cohesion;
    var tau = min(trialShear,limit);
    if trialShear > limit && pressure > 0 {
        // y = tau - limit, x - y = G*dt*plastic shear rate.
        // Solve y*(q+x-y) = span*(x-y) using the stable smaller root.
        let x = trialShear-limit;
        let span = 0.38*cfg_friction*pressure;
        let q = 10*dt*0.279*sqrt(pressure)/0.48;
        let sum = x+span+q;
        tau += 2*x*span/(sum+sqrt(max(0,sum*sum-4*x*span)));
    }
    return tau;
}

@compute @workgroup_size(64)
fn scatter(@builtin(global_invocation_id) id: vec3u) {
    if id.x >= count { return; }
    let p = particles[id.x];
    // Bed-relative column height, 5 cm per vertical cell. Eight substeps/frame.
    let x = u32(clamp(p.x.x, 0., 239.));
    let lane = select(0u, u32(p.x.y)/12u, cfg_coast);
    let column = lane*240u+x;
    let h = depth[column];
    let height = p.x.y-f32(12u*lane)-3.;
    var wet = moisture[id.x];
    if h > 0. && h >= max(0., height)*.05 {
        wet += (1.-wet)*(1.-exp(-dt/(60.*.18)));
    } else {
        wet *= exp(-dt/(60.*6.));
    }
    moisture[id.x] = wet;
    var cohesion = max(cfg_cohesion, .09*wet);
    var transported = p.v;
    if cfg_coast {
        // Saturation weakens capillary bonds. Flow in m/s, 5 cm/cell, 60 Hz.
        let submerged = smoothstep(0., .045, h-.05*height);
        cohesion *= 1.-.94*submerged;
        let waterSpeed = .36*tanh(depth[2160u+column]/1.08);
        let shear = submerged*smoothstep(.15, 1.8, height);
        transported.x += (waterSpeed-p.v.x)*shear*(1.-exp(-.36*dt));
    }
    let F = identity + p.C*dt;
    let trial = F*p.B*transpose(F);
    // Spectral decomposition in 2D. The deviatoric part has eigenvalues ±r.
    let mean = 0.5*(trial[0].x+trial[1].y);
    let dev = vec2f(trial[0].x-mean,trial[0].y);
    let r = length(dev);
    let axis = mat2x2f(dev,vec2f(dev.y,-dev.x))*(1/max(r,1e-7));
    let eps = 0.5*log(max(vec2f(mean+r,mean-r),vec2f(0.001)));
    // Cohesionless Drucker-Prager return in principal log strain space.
    // Moist grains sustain a limited tensile stress and shear at zero pressure.
    let compression = clamp(-0.5*(eps.x+eps.y),-cohesion/80,0.35);
    let pressure = 40*compression;
    let tau = returnShear(10*(eps.x-eps.y), pressure, cohesion);
    let shear = tau/20;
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
            let mv = vec2i(round(f32(mass)*(transported+affine*(off-w))));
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
    let row = select(k/240u, (k/240u)%12u, cfg_coast);
    if row <= 3u && v.y < 0 {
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

fn quietContact(support: f32, density: f32, v: vec2f, C: mat2x2f) -> f32 {
    // Slow, nearly rigid contacts lose energy to rolling resistance.
    // A velocity gradient or renewed impact releases the contact.
    let strainRate = length(vec2f(C[0].x-C[1].y,C[0].y+C[1].x));
    return support * smoothstep(0.36,0.95,density) *
                (1-smoothstep(0.004,0.024,length(v))) *
                (1-smoothstep(0.003,0.018,strainRate));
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
    var density = 0.0;
    var C = mat2x2f();
    for(var j=0;j<3;j++) {
        for(var i=0;i<3;i++) {
            let off = vec2f(f32(i),f32(j));
            let n = vec2u(base+off);
            let k = n.x+240u*n.y;
            let weight = wx[i]*wy[j];
            density += weight*f32(atomicLoad(&grid[k].mass))/scale;
            let u = velocity[k]*weight;
            let d = off-w;
            v += u;
            C += mat2x2f(u*d.x,u*d.y)*4;
        }
    }
    // Plastic pore collapse. Relax only excess isotropic compression
    // in loose material. Dense regions retain elastic load support.
    let B = particles[id.x].B;
    let loose = 1-smoothstep(2.4,3.5,density);
    let crush = max(0,0.990-sqrt(max(0,determinant(B))));
    particles[id.x].B = B*(1+0.12*loose*crush);

    // Dissipate slow oscillations in packed contacts, leaving the
    // falling jet and rapid avalanches free to accelerate.
    // A freely falling packet receives the entire downward gravity kick.
    let support = smoothstep(-1.0,-0.72,(v.y-particles[id.x].v.y)/(dt*cfg_gravity));
    let contact = smoothstep(0.65,1.8,density)*(1-smoothstep(0.015,0.09,length(v)));
    v *= 1-0.035*contact;
    // Static friction dead band below a fraction of one gravity kick.
    v *= 1-contact*(1-smoothstep(0.00024,0.00085,length(v)));
    let quiet = quietContact(support, density, v, C);
    v *= 1-0.82*quiet;
    C *= 1-0.10*contact-0.48*quiet;
    var next = clamp(x+v*dt,vec2f(2,3),vec2f(237,109));
    if cfg_coast {
        let bottom = 12.*floor(x.y/12.);
        next.y = clamp(next.y,bottom+3.,bottom+9.);
    }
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
