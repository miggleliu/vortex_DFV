// host-side stand-in for libvortex + the kernel: runs kernel.cpp natively to cross-check the host model
#include <vortex.h>
#include <stdlib.h>
#include <string.h>
#include <map>
#define main kernel_main
#include "../kernel.cpp"
#undef main
struct buf { uint8_t* p; uint64_t sz; };
extern "C" {
int vx_dev_open(vx_device_h* h){ *h=(vx_device_h)1; return 0; }
int vx_dev_close(vx_device_h){ return 0; }
int vx_dev_caps(vx_device_h, uint32_t id, uint64_t* v){ *v = id==VX_CAPS_NUM_THREADS?4: id==VX_CAPS_NUM_WARPS?4: id==VX_CAPS_NUM_CORES?2: 64; return 0; }
int vx_mem_alloc(vx_device_h, uint64_t sz, int, vx_buffer_h* h){ buf* b=new buf{(uint8_t*)calloc(sz,1),sz}; *h=(vx_buffer_h)b; return 0; }
int vx_mem_address(vx_buffer_h h, uint64_t* a){ *a=(uint64_t)(uintptr_t)((buf*)h)->p; return 0; }
int vx_mem_free(vx_buffer_h){ return 0; }
int vx_copy_to_dev(vx_buffer_h h,const void* s,uint64_t o,uint64_t n){ memcpy(((buf*)h)->p+o,s,n); return 0; }
int vx_copy_from_dev(void* d,vx_buffer_h h,uint64_t o,uint64_t n){ memcpy(d,((buf*)h)->p+o,n); if (getenv("CORRUPT") && n>1000) ((uint32_t*)d)[n/8] ^= 4; return 0; }
int vx_upload_kernel_file(vx_device_h,const char*,vx_buffer_h* h){ *h=nullptr; return 0; }
int vx_upload_bytes(vx_device_h,const void* s,uint64_t n,vx_buffer_h* h){ buf* b=new buf{(uint8_t*)malloc(n),n}; memcpy(b->p,s,n); *h=(vx_buffer_h)b; return 0; }
int vx_start(vx_device_h, vx_buffer_h, vx_buffer_h a){ g_arg=((buf*)a)->p; return kernel_main(); }
int vx_ready_wait(vx_device_h, uint64_t){ return 0; }
}
