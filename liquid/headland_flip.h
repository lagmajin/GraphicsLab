#pragma once
#include <memory>

// The display grid is 320 x 240, row major, with 8.5 cm spacing.
struct FlipSurface { float z, u, v, vertical, film; };
struct FlipProbe { float bed, particles, density, top, momentum, film, detached; };
struct FlightSample {float x[3],v[3];};
struct ReturnCell {float down,energy,count;};
struct ShoreState {float eddy,k,epsilon,air,bubbles,sand,drag,landing;};
struct ReturnStats {int launched,landed,rock,expired,flying;float entrySpeed;};
class HeadlandFlip {
    struct State;
    std::unique_ptr<State> state;
public:
    static void testLanding();
    explicit HeadlandFlip(const float* bed,float gain=1.f,int tideLayers=0,const float* shelf=nullptr);
    ~HeadlandFlip();
    bool fineSurface(unsigned char* out);
    void saveRock(const char* path) const;
    bool bubbles(unsigned char* volume);
    void velocity(short* xyz); // local MAC faces in mm/s, dry cells use -32768
    void flightWeights(unsigned char* weights,int n);
    void snapshot(FlightSample* result,int count);
    void density(unsigned char* voxels,bool local=false); // 162 x 122 x 42, 32 units per particle
    ReturnStats exchange(const float* discharge,ReturnCell* result,const ShoreState* shore);
    void step(float seconds, FlipSurface* output, bool verify=false,FlipProbe* probes=nullptr,
              float* wallPressure=nullptr,float* impacts=nullptr);
};
