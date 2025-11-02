Purpose

This repository builds `ign_tool` which supports CPU zstd compression and optional nvCOMP GPU compression. Use the x64 Native Tools Developer Command Prompt for Visual Studio2022 when building with CUDA/nvCOMP.

Quick steps (recommended)

1. Open "x64 Native Tools Command Prompt for VS2022".
2. Clean previous build:
 rmdir /s /q build

3. Configure + build (Visual Studio generator):
 cmake -S . -B build -G "Visual Studio172022" -A x64 -DUSE_NVCOMP=ON -DNVCOMP_ROOT="C:/Program Files/NVIDIA nvCOMP" -DUSE_ZSTD=ON -DZSTD_ROOT="C:/Program Files/zstd-v1.5.7-win64"
 cmake --build build --config Release --target ign_tool

Notes:
- If `nvCOMP` is not installed or not found, pass `-DUSE_NVCOMP=OFF` to build host-only.
- If CMake picks wrong toolchain (x86 libs), open the x64 Developer Command Prompt first.

Direct nvcc fallback (only if needed)

If you must compile with `nvcc` directly (not recommended unless you know your toolchain):

nvcc -ccbin "C:/Program Files/Microsoft Visual Studio/2022/Community/VC/Tools/MSVC/<ver>/bin/Hostx64/x64/cl.exe" -DUSE_ZSTD kernel.cu "C:/Program Files/zstd-v1.5.7-win64/dll/libzstd.lib" -I"C:/Program Files/zstd-v1.5.7-win64/include" -o ign_tool.exe

If linking against import lib fails, prefer building with CMake so the correct CRT and CUDA linker flags are used.

Testing (after successful build)

1. Ensure `libzstd.dll` (if used) is in the same folder as the exe or on PATH.
2. Run round-trip test (from repo root):
 .\build\Release\ign_tool.exe compress README.md test.ign
 .\build\Release\ign_tool.exe decompress test.ign test_out.md
 fc README.md test_out.md

Automated test script

I included `test.ps1` which automates the configure/build/test steps in a Developer Command Prompt. Run it from repo root in the x64 Developer Command Prompt.

Troubleshooting

- nvcc crashes (cudafe++ access violation): ensure you launched the x64 Developer Command Prompt and your CUDA version is compatible with VS2022.
- Link errors referencing `___chkstk_ms` or other CRT helpers: make sure you use MSVC-built zstd import/static libs, or link the proper MSVC CRT libs when invoking nvcc.
- Missing DLL at runtime (0xC0000135): copy `libzstd.dll` from your zstd `dll` directory to the exe folder or add the directory to PATH.

If you'd like, I can:
- Add a CMake target to bundle `libzstd.dll` into an installer directory.
- Create a small CI script for GitHub Actions to build and test on Windows (requires runner with CUDA if nvCOMP is tested).

