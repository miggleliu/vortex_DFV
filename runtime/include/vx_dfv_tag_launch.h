// SPDX-License-Identifier: Apache-2.0
#pragma once

#include <VX_types.h>
#include <vortex.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>

// Pre-launch DCR configuration for the cache-tag regression. Bank 0 uses bit
// 0 for request admission and bit 16 for the final init clear. The hardware
// LFSRs release the gates while the kernel is running.
namespace vx_tag_regression {
constexpr uint32_t gates = (1u << 16) | 1u;

inline int disable(vx_device_h device) {
    int ctrl = vx_dcr_write(device, VX_DCR_BASE_DFV_CTRL, 0);
    int release = vx_dcr_write(device, VX_DCR_BASE_DFV_TAG_RELEASE, gates);
    return ctrl ? ctrl : release;
}

inline int start(vx_device_h device, vx_buffer_h kernel, vx_buffer_h args, bool enabled) {
    if (!enabled)
        return vx_start(device, kernel, args);

    const char* selection = std::getenv("VORTEX_DFV_TAG_GATES");
    if (!selection)
        selection = "none";  // The combo runner explicitly selects the cache-tag experiment.
    bool both = std::strcmp(selection, "both") == 0;
    bool core_req = both || std::strcmp(selection, "core_req") == 0;
    bool last_init = both || std::strcmp(selection, "last_init") == 0;
    if (!core_req && !last_init && std::strcmp(selection, "none") != 0) {
        std::fprintf(stderr, "Invalid VORTEX_DFV_TAG_GATES '%s' (use none, core_req, last_init, or both)\n", selection);
        return -1;
    }
    const struct { uint32_t address, value; } writes[] = {
        {VX_DCR_BASE_DFV_TAG_RELEASE, gates},
        {VX_DCR_BASE_DFV_TAG_SET_SEED, 0x00110022},
        {VX_DCR_BASE_DFV_TAG_REL_SEED, 0x00600000},
        {VX_DCR_BASE_DFV_TAG_THRESHOLDS, 0x80008000},
        {VX_DCR_BASE_DFV_TAG_RANDOM, gates},
        {VX_DCR_BASE_DFV_TAG_CORE_REQ_ARM, uint32_t(core_req)},
        {VX_DCR_BASE_DFV_TAG_LAST_INIT_ARM, uint32_t(last_init)},
    };
    for (const auto& write : writes) {
        int result = vx_dcr_write(device, write.address, write.value);
        if (result) {
            disable(device);
            return result;
        }
    }
    int result = vx_dcr_write(device, VX_DCR_BASE_DFV_CTRL, 1);
    if (!result)
        result = vx_start(device, kernel, args);
    if (result)
        disable(device);
    return result;
}

inline int wait(vx_device_h device, uint64_t timeout, bool enabled) {
    int result = vx_ready_wait(device, timeout);
    if (result || !enabled)
        return result;
    return disable(device);
}
} // namespace vx_tag_regression
