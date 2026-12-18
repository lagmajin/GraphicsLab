#include "headland_runoff.h"
using namespace coast;
int main(int argc,char** argv)try{
 if(argc!=5 && argc!=6)throw std::runtime_error("headland_runoff sea.bin ebb.bin|--live-feed output frames [volume.bin.local]");
 bool replay=std::string(argv[2])=="--live-feed";
 std::ifstream sea(argv[1],std::ios::binary),ebb;
 if(!replay)ebb.open(argv[2],std::ios::binary);
 std::ifstream maps("assets/headland/rock_face_03.rgba2",std::ios::binary);
 std::vector<unsigned char> material(512*512*8);
 if(!maps.read((char*)material.data(),material.size()))throw std::runtime_error("cliff maps");
 int frames=std::stoi(argv[4]);
 if(frames<1||frames>1800||!sea||(!replay&&!ebb)||(replay&&argc!=6))throw std::runtime_error("invalid frame count or input");
 Runoff film(argv[3]);
 auto& m=film.m;auto& water=film.water;auto& tile=film.tile;
 std::ifstream local;
 if(argc==6)local.open(argv[5],std::ios::binary);
 for(int f=0;f<frames;f++){
  sea.seekg(7372800ll*f);
  if(!sea.read((char*)m.fields.data(),m.fields.size()*4)||(!replay&&!ebb.read((char*)water.data(),water.size()*4)))
   throw std::runtime_error("truncated input");
  if(argc==6 && !local.read((char*)tile.data(),N))throw std::runtime_error("short patch");
  if(!f)m.carved(material);
  // Replay the live supply on a fixed recorded trajectory, without re-solving FLIP.
  if(replay)for(int i=0;i<320*240;i++){
   const float* g=&m.fields[12*i];
   water[4*i+1]=std::min(.024f,g[1]-g[0])*std::min(1.f,std::hypot(g[2],g[3]));
  }
  film.advance(f,argc==6);
 }
 film.finish(frames);
 return 0;
}catch(const std::exception& e){std::cerr<<e.what()<<std::endl;return 1;}
