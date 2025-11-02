cmake_minimum_required(VERSION 3.18)
project(ign_tool LANGUAGES C CXX CUDA)

# Options
option(USE_NVCOMP "Enable nvCOMP GPU compression/decompression" OFF)
option(USE_ZSTD "Enable zstd CPU compression/decompression" OFF)

set(CMAKE_CXX_STANDARD14)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Default roots
if(NOT DEFINED ZSTD_ROOT)
 set(ZSTD_ROOT "C:/Program Files/zstd-v1.5.7-win64")
endif()
if(NOT DEFINED NVCOMP_ROOT)
 set(NVCOMP_ROOT "C:/Program Files/NVIDIA nvCOMP/v5.0")
endif()

# Always use the CUDA source (single project file)
set(SRC "kernel.cu")
enable_language(CUDA)

# Add executable
add_executable(ign_tool ${SRC})

# Try to locate nvCOMP automatically (search NVCOMP_ROOT and build output)
set(NVCOMP_LIB_FOUND "")
set(NVCOMP_INCLUDE_DIR "")

# Helper to search common locations
set(_candidate_paths "${NVCOMP_ROOT}" "${NVCOMP_ROOT}/lib/13" "${NVCOMP_ROOT}/lib/12" "${NVCOMP_ROOT}/lib/11" "${CMAKE_BINARY_DIR}/Release" "${CMAKE_BINARY_DIR}")
foreach(_p IN LISTS _candidate_paths)
 if(EXISTS "${_p}")
 # look for nvcomp import lib
 file(GLOB_RECURSE _libs RELATIVE "${_p}" "${_p}/**/nvcomp*.lib" "${_p}/**/nvcomp*.a")
 if(_libs)
 list(GET _libs 0 _librel)
 set(NVCOMP_LIB_FOUND "${_p}/${_librel}")
 endif()
 # include dir
 file(GLOB_RECURSE _incs RELATIVE "${_p}" "${_p}/**/nvcomp/lz4.h" "${_p}/**/nvcomp.h" "${_p}/**/nvcomp/*.h")
 if(_incs)
 list(GET _incs 0 _increl)
 get_filename_component(NVCOMP_INCLUDE_DIR "${_p}/${_increl}" DIRECTORY)
 endif()
 endif()
endforeach()

if(NVCOMP_LIB_FOUND)
 message(STATUS "nvCOMP import lib found: ${NVCOMP_LIB_FOUND}")
 # enable nvCOMP automatically
 set(USE_NVCOMP ON CACHE BOOL "Enable nvCOMP GPU compression/decompression" FORCE)
endif()

if(USE_NVCOMP)
 target_compile_definitions(ign_tool PRIVATE USE_NVCOMP)
 if(NVCOMP_INCLUDE_DIR)
 target_include_directories(ign_tool PRIVATE ${NVCOMP_INCLUDE_DIR})
 endif()
 if(NVCOMP_LIB_FOUND)
 target_link_libraries(ign_tool PRIVATE "${NVCOMP_LIB_FOUND}")
 else()
 message(WARNING "USE_NVCOMP is enabled but nvCOMP import lib not found; ensure nvcomp.lib is available during link")
 endif()
endif()

# zstd detection and handling
if(USE_ZSTD)
 target_compile_definitions(ign_tool PRIVATE USE_ZSTD)
 set(ZSTD_INCLUDE_DIR "${ZSTD_ROOT}/include")
 set(ZSTD_DLL "${ZSTD_ROOT}/dll/libzstd.dll")
 if(EXISTS ${ZSTD_INCLUDE_DIR})
 message(STATUS "zstd include dir: ${ZSTD_INCLUDE_DIR}")
 target_include_directories(ign_tool PRIVATE ${ZSTD_INCLUDE_DIR})
 else()
 message(WARNING "zstd include not found at ${ZSTD_INCLUDE_DIR}")
 endif()
 if(EXISTS ${ZSTD_DLL})
 add_custom_command(TARGET ign_tool POST_BUILD
 COMMAND ${CMAKE_COMMAND} -E copy_if_different "${ZSTD_DLL}" $<TARGET_FILE_DIR:ign_tool>
 COMMENT "Copying zstd DLL to target directory")
 message(STATUS "Will copy zstd DLL from ${ZSTD_DLL} to target output directory")
 endif()
endif()

# Installation (optional)
install(TARGETS ign_tool RUNTIME DESTINATION bin)

message(STATUS "Project: ${PROJECT_NAME}")
message(STATUS "USE_NVCOMP=${USE_NVCOMP}")
message(STATUS "USE_ZSTD=${USE_ZSTD}")
message(STATUS "ZSTD_ROOT=${ZSTD_ROOT}")
message(STATUS "NVCOMP_ROOT=${NVCOMP_ROOT}")

if(MSVC)
 message(STATUS "On Windows prefer running from an x64 Native Tools Developer Command Prompt before calling CMake to ensure the x64 toolchain is selected.")
endif()
