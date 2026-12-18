float hash(float2 p){
 uint2 v=asuint(int2(floor(p)));
 uint n=v.x*0x9e3779b9u+v.y*0x85ebca6bu+0x165667b1u;
 n=(n^(n>>16))*0x7feb352du;
 n=(n^(n>>15))*0x846ca68bu;
 return float(n^(n>>16))*2.3283064e-10;
}
float noise(float2 p){
 float2 i=floor(p),f=frac(p);f=f*f*(3-2*f);
 return lerp(lerp(hash(i),hash(i+float2(1,0)),f.x),lerp(hash(i+float2(0,1)),hash(i+1),f.x),f.y);
}
float fb(float2 p){
 float v=0;
 [unroll]for(int k=0;k<5;k++){v+=noise(p)*(.52*exp2(-float(k)));p=float2(1.67*p.x-1.21*p.y,1.21*p.x+1.67*p.y)+3.8;}
 return v;
}
// High oblique camera. Positive y points inland. All patterns except the
// sensor grain are evaluated in beach coordinates, including the wet line.
// A wave group changes the reach of successive swashes. Re-evaluating
// previous levels in world coordinates also works when seeking the camera.
float swash(float t,float x,float reach){
 float phase=1.16*t-.105*x+.31*sin(.71*x)-1.4
            +.38*(.85*sin(.43*x+.73*t)+.42*sin(.93*x-.54*t));
 float group=1+.11*sin(.46*t+.39*x)+.06*sin(.72*t-.28*x);
 return .19*sin(.23*t+.056*x)+reach*group*(.5+.5*sin(phase+.22*cos(phase)))-1.35;
}

static const int2 beachSize=int2(384,160);
static const float2 beachOrigin=float2(-24,-7);
static const float beachStep=.125;
float bayLine(float2 p){
 return 1.45+1.13*sin(.27*p.x+.45)+.72*(fb(p*.26)-.5);
}
float terrain(float2 p){
 float2 q=p+float2(.32,-.21)*noise(.68*p);
 return .17*(fb(q*.68)-.5)+.037*(fb(q*3.7)-.5)
       +.012*(noise(q*14)-.5);
}
float runupLimit(float2 p){
 return 3.85+.67*sin(.56*p.x)+.44*fb(p*.73);
}
float edgeDetail(float2 p){
 float bed=fb(p*.73);
 float fingers=fb(float2(5.4*p.x+.63*p.y+bed,1.1*p.y));
 return .22*(fb(p*2.8)-.5)+.22*(fingers-.5)-2.5*terrain(p);
}
