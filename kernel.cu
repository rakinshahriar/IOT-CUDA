#include "cuda_runtime.h"
#include "device_launch_parameters.h"

#include <cstdio>
#include <cstdint>
#include <vector>
#include <string>
#include <fstream>
#include <iostream>
#include <cstring>

// Optional zstd support
#ifdef USE_ZSTD
#include <zstd.h>
#ifdef _WIN32
#include <windows.h>
#endif
#endif

// Optional nvCOMP support (runtime-loaded DLL)
#ifdef USE_NVCOMP
// Use nvCOMP headers and direct calls when building with USE_NVCOMP
#include <nvcomp/lz4.h>
#include <nvcomp/gdeflate.h>
#include <nvcomp/cascaded.h>
#ifdef _WIN32
#include <windows.h>
#include <tlhelp32.h>
#else
#include <dlfcn.h>
#include <dirent.h>
#include <sys/stat.h>
#include <unistd.h>
#endif
#include <memory>
#endif

// .ign header layout
struct IgnHeader {
 char magic[4]; // 'I','G','N','1'
 uint8_t version;
 uint8_t method; //0=none,1=zstd-CPU,2=nvcomp-GPU
 uint8_t reserved[6];
 uint64_t uncompressed_size;
 uint64_t compressed_size;
};

enum Method : uint8_t { METHOD_NONE =0, METHOD_ZSTD_CPU =1, METHOD_NVCOMP_GPU =2 };

static bool isCudaAvailable()
{
 int deviceCount =0;
 cudaError_t err = cudaGetDeviceCount(&deviceCount);
 return (err == cudaSuccess && deviceCount >0);
}

// zstd support: on Windows load libzstd.dll at runtime to avoid CRT mismatches
#ifdef USE_ZSTD
#ifdef _WIN32
typedef size_t (*ZSTD_compressBound_t)(size_t);
typedef size_t (*ZSTD_compress_t)(void*, size_t, const void*, size_t, int);
typedef size_t (*ZSTD_decompress_t)(void*, size_t, const void*, size_t);
typedef unsigned (*ZSTD_isError_t)(size_t);
typedef const char* (*ZSTD_getErrorName_t)(size_t);

static struct ZstdFuncs {
 ZSTD_compressBound_t compressBound = nullptr;
 ZSTD_compress_t compress = nullptr;
 ZSTD_decompress_t decompress = nullptr;
 ZSTD_isError_t isError = nullptr;
 ZSTD_getErrorName_t getErrorName = nullptr;
 HMODULE handle = nullptr;
} zstd;

static bool load_zstd()
{
 if (zstd.handle) return true;
 // try exe dir
 char path[MAX_PATH] = {0};
 if (GetModuleFileNameA(NULL, path, MAX_PATH)) {
 std::string exeDir(path);
 size_t pos = exeDir.find_last_of("\\/");
 if (pos != std::string::npos) exeDir = exeDir.substr(0, pos);
 std::string dllPath = exeDir + "\\libzstd.dll";
 zstd.handle = LoadLibraryA(dllPath.c_str());
 }
 if (!zstd.handle) zstd.handle = LoadLibraryA("libzstd.dll");
 if (!zstd.handle) return false;
 zstd.compressBound = (ZSTD_compressBound_t)GetProcAddress(zstd.handle, "ZSTD_compressBound");
 zstd.compress = (ZSTD_compress_t)GetProcAddress(zstd.handle, "ZSTD_compress");
 zstd.decompress = (ZSTD_decompress_t)GetProcAddress(zstd.handle, "ZSTD_decompress");
 zstd.isError = (ZSTD_isError_t)GetProcAddress(zstd.handle, "ZSTD_isError");
 zstd.getErrorName = (ZSTD_getErrorName_t)GetProcAddress(zstd.handle, "ZSTD_getErrorName");
 return (zstd.compressBound && zstd.compress && zstd.decompress && zstd.isError && zstd.getErrorName);
}

static bool compress_cpu_zstd(const std::vector<uint8_t>& in, std::vector<uint8_t>& out, int level =3)
{
 if (!load_zstd()) return false;
 size_t bound = zstd.compressBound(in.size());
 out.resize(bound);
 size_t cSize = zstd.compress(out.data(), bound, in.data(), in.size(), level);
 if (zstd.isError(cSize)) {
 std::fprintf(stderr, "zstd compression failed: %s\n", zstd.getErrorName(cSize));
 out.clear();
 return false;
 }
 out.resize(cSize);
 return true;
}

static bool decompress_cpu_zstd(const std::vector<uint8_t>& in, std::vector<uint8_t>& out, size_t original_size)
{
 if (!load_zstd()) return false;
 out.resize(original_size);
 size_t dSize = zstd.decompress(out.data(), original_size, in.data(), in.size());
 if (zstd.isError(dSize)) {
 std::fprintf(stderr, "zstd decompression failed: %s\n", zstd.getErrorName(dSize));
 out.clear();
 return false;
 }
 if (dSize != original_size) {
 std::fprintf(stderr, "zstd decompressed size mismatch: expected %zu got %zu\n", original_size, dSize);
 }
 return true;
}

#else // non-windows direct calls
static bool compress_cpu_zstd(const std::vector<uint8_t>& in, std::vector<uint8_t>& out, int level =3)
{
 size_t bound = ZSTD_compressBound(in.size());
 out.resize(bound);
 size_t cSize = ZSTD_compress(out.data(), bound, in.data(), in.size(), level);
 if (ZSTD_isError(cSize)) {
 std::fprintf(stderr, "zstd compression failed: %s\n", ZSTD_getErrorName(cSize));
 out.clear();
 return false;
 }
 out.resize(cSize);
 return true;
}

static bool decompress_cpu_zstd(const std::vector<uint8_t>& in, std::vector<uint8_t>& out, size_t original_size)
{
 out.resize(original_size);
 size_t dSize = ZSTD_decompress(out.data(), original_size, in.data(), in.size());
 if (ZSTD_isError(dSize)) {
 std::fprintf(stderr, "zstd decompression failed: %s\n", ZSTD_getErrorName(dSize));
 out.clear();
 return false;
 }
 if (dSize != original_size) {
 std::fprintf(stderr, "zstd decompressed size mismatch: expected %zu got %zu\n", original_size, dSize);
 }
 return true;
}
#endif
#endif // USE_ZSTD

// nvCOMP runtime loader and wrappers
#ifdef USE_NVCOMP
// Compress single-chunk input using nvCOMP batched LZ4 API (direct calls)
static bool compress_gpu_nvcomp(const std::vector<uint8_t>& in, std::vector<uint8_t>& out)
{
 if (in.empty()) { out.clear(); return true; }
 if (!isCudaAvailable()) { std::fprintf(stderr, "CUDA not available\n"); return false; }

 cudaStream_t stream = nullptr;
 if (cudaStreamCreate(&stream) != cudaSuccess) { std::fprintf(stderr, "cudaStreamCreate failed\n"); return false; }
 const size_t batch_size =1;

 // allocate and copy input
 void* d_input = nullptr;
 if (cudaMalloc(&d_input, in.size()) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_input failed\n"); cudaStreamDestroy(stream); return false; }
 if (cudaMemcpyAsync(d_input, in.data(), in.size(), cudaMemcpyHostToDevice, stream) != cudaSuccess) { std::fprintf(stderr, "cudaMemcpyAsync to device failed\n"); cudaFree(d_input); cudaStreamDestroy(stream); return false; }

 void* h_uncomp_ptrs[1] = { d_input };
 void** d_uncomp_ptrs = nullptr;
 if (cudaMalloc(&d_uncomp_ptrs, sizeof(void*) * batch_size) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_uncomp_ptrs failed\n"); cudaFree(d_input); cudaStreamDestroy(stream); return false; }
 if (cudaMemcpyAsync(d_uncomp_ptrs, h_uncomp_ptrs, sizeof(void*) * batch_size, cudaMemcpyHostToDevice, stream) != cudaSuccess) { std::fprintf(stderr, "cudaMemcpyAsync d_uncomp_ptrs failed\n"); cudaFree(d_uncomp_ptrs); cudaFree(d_input); cudaStreamDestroy(stream); return false; }

 size_t h_uncomp_sizes[1] = { in.size() };
 size_t* d_uncomp_sizes = nullptr;
 if (cudaMalloc(&d_uncomp_sizes, sizeof(size_t) * batch_size) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_uncomp_sizes failed\n"); cudaFree(d_uncomp_ptrs); cudaFree(d_input); cudaStreamDestroy(stream); return false; }
 if (cudaMemcpyAsync(d_uncomp_sizes, h_uncomp_sizes, sizeof(size_t) * batch_size, cudaMemcpyHostToDevice, stream) != cudaSuccess) { std::fprintf(stderr, "cudaMemcpyAsync d_uncomp_sizes failed\n"); cudaFree(d_uncomp_sizes); cudaFree(d_uncomp_ptrs); cudaFree(d_input); cudaStreamDestroy(stream); return false; }

 // query temp and max output size via nvCOMP direct API
 size_t temp_bytes =0;
 nvcompStatus_t st = nvcompBatchedLZ4CompressGetTempSize(batch_size, (const void* const*)d_uncomp_ptrs, d_uncomp_sizes, &temp_bytes);
 if (st != nvcompStatusSuccess) {
 // Fallback: if temp-size API not available in this nvCOMP build, estimate temp_bytes
 std::fprintf(stderr, "nvcomp get temp size failed (%d) - using fallback estimate\n", (int)st);
 // Query max_out_chunk to estimate a safe temp size
 size_t max_out_chunk =0;
 nvcompStatus_t st2 = nvcompBatchedLZ4CompressGetMaxOutputChunkSize(batch_size, (const void* const*)d_uncomp_ptrs, d_uncomp_sizes, &max_out_chunk);
 if (st2 == nvcompStatusSuccess && max_out_chunk >0) {
 // heuristic: temp buffer = max_out_chunk
 temp_bytes = max_out_chunk;
 } else {
 // conservative default:1MB
 temp_bytes =1 <<20;
 }
 }
 size_t max_out_chunk =0;
 st = nvcompBatchedLZ4CompressGetMaxOutputChunkSize(batch_size, (const void* const*)d_uncomp_ptrs, d_uncomp_sizes, &max_out_chunk);
 if (st != nvcompStatusSuccess) { std::fprintf(stderr, "nvcomp get max out failed: %d\n", (int)st); goto fail; }

 void* d_temp = nullptr;
 if (cudaMalloc(&d_temp, temp_bytes) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_temp failed\n"); goto fail; }
 void* d_out_buf = nullptr;
 if (cudaMalloc(&d_out_buf, max_out_chunk * batch_size) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_out_buf failed\n"); cudaFree(d_temp); goto fail; }

 void* h_comp_ptrs[1] = { d_out_buf };
 void** d_comp_ptrs = nullptr;
 if (cudaMalloc(&d_comp_ptrs, sizeof(void*) * batch_size) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_comp_ptrs failed\n"); cudaFree(d_out_buf); cudaFree(d_temp); goto fail; }
 if (cudaMemcpyAsync(d_comp_ptrs, h_comp_ptrs, sizeof(void*) * batch_size, cudaMemcpyHostToDevice, stream) != cudaSuccess) { std::fprintf(stderr, "cudaMemcpyAsync d_comp_ptrs failed\n"); cudaFree(d_comp_ptrs); cudaFree(d_out_buf); cudaFree(d_temp); goto fail; }

 size_t* d_comp_sizes = nullptr;
 if (cudaMalloc(&d_comp_sizes, sizeof(size_t) * batch_size) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_comp_sizes failed\n"); cudaFree(d_comp_ptrs); cudaFree(d_out_buf); cudaFree(d_temp); goto fail; }

 st = nvcompBatchedLZ4CompressAsync((const void* const*)d_uncomp_ptrs, d_uncomp_sizes, (void* const*)d_comp_ptrs, d_comp_sizes, d_temp, temp_bytes, batch_size, stream);
 if (st != nvcompStatusSuccess) { std::fprintf(stderr, "nvcomp compress async failed: %d\n", (int)st); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_out_buf); cudaFree(d_temp); goto fail; }

 if (cudaStreamSynchronize(stream) != cudaSuccess) { std::fprintf(stderr, "cudaStreamSynchronize failed\n"); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_out_buf); cudaFree(d_temp); goto fail; }

 size_t h_comp_sizes[1] = {0};
 if (cudaMemcpy(&h_comp_sizes[0], d_comp_sizes, sizeof(size_t), cudaMemcpyDeviceToHost) != cudaSuccess) { std::fprintf(stderr, "cudaMemcpy comp sizes failed\n"); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_out_buf); cudaFree(d_temp); goto fail; }

 size_t compressed_bytes = h_comp_sizes[0];
 if (compressed_bytes ==0) { out.clear(); }
 else {
 out.resize(compressed_bytes);
 if (cudaMemcpy(out.data(), d_out_buf, compressed_bytes, cudaMemcpyDeviceToHost) != cudaSuccess) { std::fprintf(stderr, "cudaMemcpy out->host failed\n"); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_out_buf); cudaFree(d_temp); goto fail; }
 }

 // cleanup
 cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_out_buf); cudaFree(d_temp);
 cudaFree(d_uncomp_sizes); cudaFree(d_uncomp_ptrs); cudaFree(d_input); cudaStreamDestroy(stream);
 return true;

fail:
 cudaFree(d_uncomp_sizes); cudaFree(d_uncomp_ptrs); cudaFree(d_input); cudaStreamDestroy(stream);
 return false;
}

// Decompress single-chunk nvCOMP LZ4 (direct calls)
static bool decompress_gpu_nvcomp(const std::vector<uint8_t>& in, std::vector<uint8_t>& out, size_t expected_size)
{
 if (in.empty()) { out.clear(); return true; }
 if (!isCudaAvailable()) { std::fprintf(stderr, "CUDA not available\n"); return false; }

 cudaStream_t stream = nullptr;
 if (cudaStreamCreate(&stream) != cudaSuccess) { std::fprintf(stderr, "cudaStreamCreate failed\n"); return false; }
 const size_t batch_size =1;

 void* d_comp = nullptr;
 if (cudaMalloc(&d_comp, in.size()) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_comp failed\n"); cudaStreamDestroy(stream); return false; }
 if (cudaMemcpyAsync(d_comp, in.data(), in.size(), cudaMemcpyHostToDevice, stream) != cudaSuccess) { std::fprintf(stderr, "cudaMemcpyAsync comp->device failed\n"); cudaFree(d_comp); cudaStreamDestroy(stream); return false; }

 void* h_comp_ptrs[1] = { d_comp };
 void** d_comp_ptrs = nullptr;
 if (cudaMalloc(&d_comp_ptrs, sizeof(void*) * batch_size) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_comp_ptrs failed\n"); cudaFree(d_comp); cudaStreamDestroy(stream); return false; }
 if (cudaMemcpyAsync(d_comp_ptrs, h_comp_ptrs, sizeof(void*) * batch_size, cudaMemcpyHostToDevice, stream) != cudaSuccess) { std::fprintf(stderr, "cudaMemcpyAsync d_comp_ptrs failed\n"); cudaFree(d_comp_ptrs); cudaFree(d_comp); cudaStreamDestroy(stream); return false; }

 size_t h_comp_sizes[1] = { in.size() };
 size_t* d_comp_sizes = nullptr;
 if (cudaMalloc(&d_comp_sizes, sizeof(size_t) * batch_size) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_comp_sizes failed\n"); cudaFree(d_comp_ptrs); cudaFree(d_comp); cudaStreamDestroy(stream); return false; }
 if (cudaMemcpyAsync(d_comp_sizes, h_comp_sizes, sizeof(size_t) * batch_size, cudaMemcpyHostToDevice, stream) != cudaSuccess) { std::fprintf(stderr, "cudaMemcpyAsync d_comp_sizes failed\n"); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_comp); cudaStreamDestroy(stream); return false; }

 size_t temp_bytes =0;
 nvcompStatus_t st = nvcompBatchedLZ4DecompressGetTempSize(batch_size, (const void* const*)d_comp_ptrs, d_comp_sizes, &temp_bytes);
 if (st != nvcompStatusSuccess) {
 std::fprintf(stderr, "nvcomp get temp size failed (%d) - using fallback estimate\n", (int)st);
 // fallback: use compressed size or a default
 temp_bytes = (in.size() >0) ? in.size() : (1 <<20);
 }

 void* d_temp = nullptr;
 if (cudaMalloc(&d_temp, temp_bytes) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_temp failed\n"); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_comp); cudaStreamDestroy(stream); return false; }

 void* d_out = nullptr;
 if (cudaMalloc(&d_out, expected_size) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_out failed\n"); cudaFree(d_temp); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_comp); cudaStreamDestroy(stream); return false; }

 void* h_out_ptrs[1] = { d_out };
 void** d_out_ptrs = nullptr;
 if (cudaMalloc(&d_out_ptrs, sizeof(void*) * batch_size) != cudaSuccess) { std::fprintf(stderr, "cudaMalloc d_out_ptrs failed\n"); cudaFree(d_out); cudaFree(d_temp); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_comp); cudaStreamDestroy(stream); return false; }
 if (cudaMemcpyAsync(d_out_ptrs, h_out_ptrs, sizeof(void*) * batch_size, cudaMemcpyHostToDevice, stream) != cudaSuccess) { std::fprintf(stderr, "cudaMemcpyAsync d_out_ptrs failed\n"); cudaFree(d_out_ptrs); cudaFree(d_out); cudaFree(d_temp); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_comp); cudaStreamDestroy(stream); return false; }

 st = nvcompBatchedLZ4DecompressAsync((const void* const*)d_comp_ptrs, d_comp_sizes, (void* const*)d_out_ptrs, (size_t*)nullptr, d_temp, temp_bytes, batch_size, stream);
 if (st != nvcompStatusSuccess) { std::fprintf(stderr, "nvcomp decompress async failed: %d\n", (int)st); cudaFree(d_temp); cudaFree(d_out_ptrs); cudaFree(d_out); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_comp); cudaStreamDestroy(stream); return false; }

 if (cudaStreamSynchronize(stream) != cudaSuccess) { std::fprintf(stderr, "cudaStreamSynchronize failed\n"); cudaFree(d_temp); cudaFree(d_out_ptrs); cudaFree(d_out); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_comp); cudaStreamDestroy(stream); return false; }

 out.resize(expected_size);
 if (cudaMemcpy(out.data(), d_out, expected_size, cudaMemcpyDeviceToHost) != cudaSuccess) { std::fprintf(stderr, "cudaMemcpy out->host failed\n"); cudaFree(d_temp); cudaFree(d_out_ptrs); cudaFree(d_out); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_comp); cudaStreamDestroy(stream); return false; }

 cudaFree(d_temp); cudaFree(d_out_ptrs); cudaFree(d_out); cudaFree(d_comp_sizes); cudaFree(d_comp_ptrs); cudaFree(d_comp); cudaStreamDestroy(stream);
 return true;
}
#endif

// Simple file helpers
static bool write_file(const std::string& path, const std::vector<uint8_t>& buf)
{
 std::ofstream ofs(path, std::ios::binary);
 if (!ofs) return false;
 ofs.write(reinterpret_cast<const char*>(buf.data()), buf.size());
 return ofs.good();
}

static bool read_file(const std::string& path, std::vector<uint8_t>& buf)
{
 std::ifstream ifs(path, std::ios::binary | std::ios::ate);
 if (!ifs) return false;
 std::streamsize size = ifs.tellg();
 ifs.seekg(0, std::ios::beg);
 if (size <0) size =0;
 buf.resize(static_cast<size_t>(size));
 if (!ifs.read(reinterpret_cast<char*>(buf.data()), size)) return false;
 return true;
}

static bool write_ign(const std::string& path, const std::vector<uint8_t>& payload, uint8_t method, uint64_t uncompressed_size)
{
 IgnHeader h;
 h.magic[0] = 'I'; h.magic[1] = 'G'; h.magic[2] = 'N'; h.magic[3] = '1';
 h.version =1;
 h.method = method;
 std::memset(h.reserved,0, sizeof(h.reserved));
 h.uncompressed_size = uncompressed_size;
 h.compressed_size = payload.size();

 std::ofstream ofs(path, std::ios::binary);
 if (!ofs) return false;
 ofs.write(reinterpret_cast<const char*>(&h), sizeof(h));
 if (!payload.empty()) ofs.write(reinterpret_cast<const char*>(payload.data()), payload.size());
 return ofs.good();
}

static bool read_ign(const std::string& path, IgnHeader& header, std::vector<uint8_t>& payload)
{
 std::ifstream ifs(path, std::ios::binary | std::ios::ate);
 if (!ifs) return false;
 std::streamsize total = ifs.tellg();
 ifs.seekg(0, std::ios::beg);
 if (total < static_cast<std::streamsize>(sizeof(IgnHeader))) return false;
 ifs.read(reinterpret_cast<char*>(&header), sizeof(header));
 if (!ifs) return false;
 if (header.magic[0] != 'I' || header.magic[1] != 'G' || header.magic[2] != 'N' || header.magic[3] != '1') return false;
 payload.resize(static_cast<size_t>(header.compressed_size));
 if (header.compressed_size >0) {
 ifs.read(reinterpret_cast<char*>(payload.data()), header.compressed_size);
 if (!ifs) return false;
 }
 return true;
}

static void print_usage()
{
 std::printf("Usage:\n ign_tool compress <input> <output.ign>\n ign_tool decompress <input.ign> <output>\n");
}

int main(int argc, char** argv)
{
 if (argc <4) { print_usage(); return 1; }

 std::string cmd = argv[1];
 std::string in = argv[2];
 std::string out = argv[3];

 if (cmd == "compress") {
 std::vector<uint8_t> inbuf;
 if (!read_file(in, inbuf)) { std::fprintf(stderr, "Failed to read input file '%s'\n", in.c_str()); return 1; }

 bool cuda = isCudaAvailable();
 uint8_t method = METHOD_NONE;
 std::vector<uint8_t> payload;

 if (cuda) {
#ifdef USE_NVCOMP
 if (compress_gpu_nvcomp(inbuf, payload)) { method = METHOD_NVCOMP_GPU; }
 else
#endif
 {
#ifdef USE_ZSTD
 if (compress_cpu_zstd(inbuf, payload)) { method = METHOD_ZSTD_CPU; }
 else
#endif
 { payload = inbuf; method = METHOD_NONE; }
 }
 } else {
#ifdef USE_ZSTD
 if (compress_cpu_zstd(inbuf, payload)) { method = METHOD_ZSTD_CPU; }
 else
#endif
 { payload = inbuf; method = METHOD_NONE; }
 }

 if (!write_ign(out, payload, method, inbuf.size())) { std::fprintf(stderr, "Failed to write output file '%s'\n", out.c_str()); return 1; }

 std::printf("Compressed '%s' -> '%s' (method=%s, original=%zu, compressed=%zu)\n",
 in.c_str(), out.c_str(), (method == METHOD_NVCOMP_GPU ? "nvCOMP-GPU" : (method == METHOD_ZSTD_CPU ? "zstd-CPU" : "none/raw")), inbuf.size(), payload.size());
 return 0;
 }
 else if (cmd == "decompress") {
 IgnHeader header; std::vector<uint8_t> payload;
 if (!read_ign(in, header, payload)) { std::fprintf(stderr, "Failed to read .ign file '%s' or file invalid\n", in.c_str()); return 1; }
 std::vector<uint8_t> outbuf;

 if (header.method == METHOD_NVCOMP_GPU) {
#ifdef USE_NVCOMP
 if (!decompress_gpu_nvcomp(payload, outbuf, static_cast<size_t>(header.uncompressed_size))) return 1;
#else
 std::fprintf(stderr, "Cannot decompress nvCOMP-GPU data in this build\n"); return 1;
#endif
 }
 else if (header.method == METHOD_ZSTD_CPU) {
#ifdef USE_ZSTD
 if (!decompress_cpu_zstd(payload, outbuf, static_cast<size_t>(header.uncompressed_size))) return 1;
#else
 std::fprintf(stderr, "Cannot decompress zstd-CPU data: zstd support not enabled at build time\n"); return 1;
#endif
 }
 else if (header.method == METHOD_NONE) { outbuf = payload; }
 else { std::fprintf(stderr, "Unsupported compression method: %u\n", header.method); return 1; }

 if (!write_file(out, outbuf)) { std::fprintf(stderr, "Failed to write output file '%s'\n", out.c_str()); return 1; }

 std::printf("Decompressed '%s' -> '%s' (method=%u, decompressed=%zu)\n", in.c_str(), out.c_str(), header.method, outbuf.size());
 return 0;
 }

 print_usage();
 return 1;
}
