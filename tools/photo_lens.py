"""Patent examples in object-to-image order. Length unit is 50 mm after scaling."""
import numpy as np

# Each row describes the interval AFTER a surface. None denotes air.
# US1998704A example I (radii at 100 mm); US3291553A (reciprocal radii at unit EFL).
DATA = {
    'sonnar': (
        [57,146.30,36.20,110,-300,23.70,200,30.70,-152.64],
        [8,.4,10,6,6.8,15,2,12],
        [(1.6185,60.5),None,(1.6711,47.3),(1.4645,65.7),(1.6890,31.2),
         None,(1.5647,55.8),(1.6711,47.3)], (656.3,589.3,486.1)),
    'gauss': (
        [1.2502,.3569,2.3802,1.1574,.8644,3.4861,-2.7105,-.6471,-2.0842,.5306,-3.3400,-1.0454],
        [.1022,.0572,.1124,.0145,.0469,.2125,.0232,.0676,.0019,.1352,.0483],
        [(1.7919,47.2),None,(1.7919,47.2),None,(1.7685,26.8),None,(1.7231,29.3),
         (1.7919,47.2),None,(1.7479,44.7),(1.7205,48.)], (643.8,546.1,480.0))
}


def indices(glass,lines):
    if glass is None:
        return np.ones(3)
    n,v=glass
    red,mid,blue=lines
    b=(n-1)/v/(blue**-2-red**-2)
    return n+b*(np.array([656.3,mid,486.1])**-2-mid**-2)


def prescription(name):
    r,t,glass,lines=DATA[name]
    r=np.array(r)*.5 if name=='sonnar' else 50/np.array(r)
    z=np.r_[0,np.cumsum(t)]*(.5 if name=='sonnar' else 50)
    rows=[]
    matrix=np.eye(2)
    prev=0
    before=np.ones(3)
    for i in reversed(range(len(r))):
        vertex=z[-1]-z[i]
        if i==5:
            # Stop position assumed halfway across the central air interval.
            stop=(vertex+prev)/2
            partial=np.array([[1,stop-prev],[0,1]])@matrix
            rows.append((stop,0,np.ones(3)))
        after=indices(glass[i-1] if i else None,lines)
        ratio=before/after
        radius=-r[i]
        matrix=np.array([[1,0],[(ratio[1]-1)/radius,ratio[1]]]) @ np.array([[1,vertex-prev],[0,1]]) @ matrix
        rows.append((vertex,radius,ratio))
        prev=vertex
        before=after
    # A collimated bundle at the front maps to height scale k at the stop.
    k=(partial@np.linalg.inv(matrix))[0,0]
    return rows,matrix,partial,k


def shader(name):
    rows,m,stop,k=prescription(name)
    ep=stop[0,1]/stop[0,0]
    def val(x):
        return f'({x:.10e})'
    defs=['#define LENS_PHOTO',f'#define PHOTO_N {len(rows)}']
    for key,v in zip(('A','B','C','D','EP','STOP','EXIT','FRONT'),
                     [*m.flatten(),ep,k,k/stop[0,0],rows[-1][0]]):
        defs.append(f'#define PHOTO_{key} {val(v)}')
    defs.append('static const float2 photoFace[PHOTO_N]={'+','.join(
        f'float2({val(z)},{val(r)})' for z,r,_ in rows)+'};')
    defs.append('static const float3 photoRatio[PHOTO_N]={'+','.join(
        'float3('+','.join(map(val,ratio))+')' for _,_,ratio in rows)+'};')
    return defs


def bundle(name,field,distance,fnumber,pupil,channel=1):
    """Independent double precision ray intersections, pupil in exit radii."""
    rows,m,s,k=prescription(name)
    ep=s[0,1]/s[0,0]
    q=.001/distance
    gap=-(m[1,1]+q*m[0,1])/(m[1,0]+q*m[0,0])
    o=np.tile([-float(field),0.,-gap],(len(pupil),1))
    limit=k*25/fnumber
    d=np.column_stack((pupil*limit/s[0,0],np.full(len(o),ep)))-o
    d/=np.linalg.norm(d,axis=1)[:,None]
    weight=d[:,2]**4
    ok=np.ones(len(o),bool)
    for z,r,ratio in rows:
        if not r:
            t=(z-o[:,2])/d[:,2]
            o+=t[:,None]*d
            ok &= (t>0)&(np.sum(o[:,:2]**2,axis=1)<=limit**2)
            continue
        v=o-[0,0,z+r]
        b=np.sum(v*d,axis=1)
        disc=b*b-np.sum(v*v,axis=1)+r*r
        t=-b-np.sign(r)*np.sqrt(np.maximum(0,disc))
        ok &= (disc>0)&(t>0)
        o+=t[:,None]*d
        normal=(o-[0,0,z+r])/r
        cos=-np.sum(normal*d,axis=1)
        eta=ratio[channel]
        sin2=eta**2*(1-cos*cos)
        ok &= (sin2<1)&(cos>0)
        d=eta*d+(eta*cos-np.sqrt(np.maximum(0,1-sin2)))[:,None]*normal
        ok &= d[:,2]>1e-5
        d[~ok]=[0,0,1]
        o[~ok]=[0,0,z]
    slope=d[:,:2]/d[:,2:]
    front=o[:,:2]+(rows[-1][0]-o[:,2:])*slope
    return front,slope,np.where(ok,weight,0)


def flare_profile(name,coating,ghosts,veil):
    """Generate media and a full-support proposal over chronological reflection pairs."""
    rows=prescription(name)[0]
    n=np.ones(3)
    media=[]
    faces=[]
    for i,(_,r,eta) in enumerate(rows):
        media.append('float3('+','.join(f'{x:.10e}' for x in n)+')')
        if r:
            faces.append(i)
        n=n/eta
    defs=['#define PHOTO_FRESNEL',
          'static const float3 photoMedium[PHOTO_N]={'+','.join(media)+'};',
          'static const float3 photoWave=float3(656.3,%.1f,486.1);'%DATA[name][3][1],
          f'#define PHOTO_VEIL ({veil:.9e})']
    if coating=='single':
        defs.append('#define PHOTO_FILM')
    if ghosts or veil:
        defs.append('#define PHOTO_STRAY')
    if ghosts:
        defs.append('#define PHOTO_GHOST')
        # Green normal-incidence Fresnel proxy with a floor for grazing rays.
        def proxy(i):
            eta=rows[i][2][1]
            return max(.002,((1-eta)/(1+eta))**2)
        pairs=[(i,j,proxy(i)*proxy(j)) for i in faces for j in faces if j<i]
        total=sum(w for _,_,w in pairs)
        cdf=0.
        entries=[]
        for i,j,w in pairs:
            cdf+=w/total
            entries.append(f'float4({i},{j},{cdf:.10e},{total/w:.10e})')
        defs.extend([f'#define PHOTO_PAIRS {len(pairs)}',
                     'static const float4 photoPair[PHOTO_PAIRS]={'+','.join(entries)+'};'])
    return defs
