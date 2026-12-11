#!/usr/bin/env python3
"""Patch ONNX Runtime 1.22.2 for TheRock / ROCm 7.x compatibility:
1. Allow explicit --rocm_version fallback when /opt/rocm/.info/version is absent.
2. Drop deprecated rocm_smi dependency (replaced by amd_smi in ROCm 7.x; hipMemGetInfo works directly).
"""
import os
import sys

root = sys.argv[1] if len(sys.argv) > 1 else "."

p = os.path.join(root, "cmake/CMakeLists.txt")
s = open(p).read()
needle = "  if (ROCM_VERSION_MATCH)"
patch = (
    "  if (NOT ROCM_VERSION_MATCH AND onnxruntime_ROCM_VERSION)\n"
    '    string(REGEX MATCH "^([0-9]+)\\\\.([0-9]+)\\\\.([0-9]+)" ROCM_VERSION_MATCH "${onnxruntime_ROCM_VERSION}")\n'
    "  endif()\n"
)
if "AND onnxruntime_ROCM_VERSION" not in s:
    assert needle in s, "needle not found in CMakeLists.txt"
    s = s.replace(needle, patch + needle, 1)
    open(p, "w").write(s)

p = os.path.join(root, "cmake/onnxruntime_providers_rocm.cmake")
s = open(p).read()
s = s.replace(
    "  find_package(rocm_smi REQUIRED)\n",
    "  # rocm_smi dropped for ROCm 7.x (hipMemGetInfo used directly)\n",
)
s = s.replace(" ${ROCM_SMI_LIBRARY}", "")
s = s.replace("  include_directories(${ROCM_SMI_INCLUDE_DIR})\n", "")
s = s.replace("  link_directories(${ROCM_SMI_LIB_DIR})\n", "")
beam_workaround = """
# Work around AMD clang-24 InlinerPass segfault on beam_search_topk.cu with -DNDEBUG
set(_ort_beam_topk_cu "${CMAKE_CURRENT_BINARY_DIR}/amdgpu/onnxruntime/contrib_ops/rocm/transformers/beam_search_topk.cu")
if(EXISTS "${_ort_beam_topk_cu}" OR onnxruntime_USE_ROCM)
  set_source_files_properties("${_ort_beam_topk_cu}" PROPERTIES COMPILE_OPTIONS "-fno-inline")
endif()
"""
if "_ort_beam_topk_cu" not in s:
    s = s + beam_workaround
open(p, "w").write(s)

p = os.path.join(root, "onnxruntime/core/providers/rocm/rocm_pch.h")
s = open(p).read().replace("#include <rocm_smi/rocm_smi.h>\n", "")
v3_compat = """
#include <hipblas/hipblas-version.h>
#if defined(hipblasVersionMajor) && hipblasVersionMajor >= 3
#ifndef hipblasGemmEx_v2
#define hipblasGemmEx_v2 hipblasGemmEx
#endif
#ifndef hipblasGemmBatchedEx_v2
#define hipblasGemmBatchedEx_v2 hipblasGemmBatchedEx
#endif
#ifndef hipblasGemmStridedBatchedEx_v2
#define hipblasGemmStridedBatchedEx_v2 hipblasGemmStridedBatchedEx
#endif
#endif
"""
if "hipblasGemmStridedBatchedEx_v2" not in s:
    s = s.replace("#include <hipblas/hipblas.h>\n", "#include <hipblas/hipblas.h>\n" + v3_compat, 1)
open(p, "w").write(s)

p = os.path.join(root, "onnxruntime/core/providers/rocm/rocm_common.h")
s = open(p).read()
old_fn = """inline void hipMemGetInfoAlt(uint32_t deviceId, size_t* pFree, size_t* pTotal) {
  const auto status = hipMemGetInfo(pFree, pTotal);
  if (status != hipSuccess) {
    size_t usedMemory = 0;
    ROCMSMI_CALL_THROW(rsmi_init(0));
    ROCMSMI_CALL_THROW(rsmi_dev_memory_total_get(deviceId, RSMI_MEM_TYPE_VIS_VRAM, pTotal));
    ROCMSMI_CALL_THROW(rsmi_dev_memory_usage_get(deviceId, RSMI_MEM_TYPE_VIS_VRAM, &usedMemory));
    *pFree = *pTotal - usedMemory;
    ROCMSMI_CALL_THROW(rsmi_shut_down());
  }
}"""
new_fn = """inline void hipMemGetInfoAlt(uint32_t /*deviceId*/, size_t* pFree, size_t* pTotal) {
  HIP_CALL_THROW(hipMemGetInfo(pFree, pTotal));
}"""
if old_fn in s:
    s = s.replace(old_fn, new_fn, 1)
    open(p, "w").write(s)

p = os.path.join(root, "onnxruntime/core/providers/rocm/rocm_call.cc")
lines = [l for l in open(p).readlines() if "rsmi_status_t" not in l]
open(p, "w").writelines(lines)

# 3. ROCm 7.x made warpSize a non-constexpr device proxy; gfx906 is Wave64 (__AMDGCN_WAVEFRONT_SIZE == 64).
p = os.path.join(root, "onnxruntime/core/providers/rocm/cu_inc/common.cuh")
s = open(p).read()
old_warp = "constexpr int GPU_WARP_SIZE = warpSize;"
new_warp = (
    "#ifdef __AMDGCN_WAVEFRONT_SIZE\n"
    "constexpr int GPU_WARP_SIZE = __AMDGCN_WAVEFRONT_SIZE;\n"
    "#else\n"
    "constexpr int GPU_WARP_SIZE = 64;\n"
    "#endif"
)
if old_warp in s:
    s = s.replace(old_warp, new_warp, 1)
    open(p, "w").write(s)

print("Patched ONNX Runtime for ROCm 7.x cleanly")
