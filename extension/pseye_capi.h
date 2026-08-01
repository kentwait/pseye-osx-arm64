//
//  pseye_capi.h — C API over the ps3eye C++ library, so Swift can drive
//  the camera without C++ interop.
//  SPDX-License-Identifier: GPL-2.0-or-later  (see LICENSE and NOTICE)
//
#ifndef PSEYE_CAPI_H
#define PSEYE_CAPI_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Opaque camera handle.
typedef struct pseye_camera pseye_camera;

// Returns the number of PS3 Eye cameras currently attached.
int pseye_count(void);

// Open the first (index 0) camera. Returns NULL if none / open failed.
pseye_camera *pseye_open(int index);

// Initialize the sensor for the given mode. width/height must be 640x480 or
// 320x240; fps is a target (the camera picks the nearest supported rate).
// Returns false on failure.
bool pseye_init(pseye_camera *cam, uint32_t width, uint32_t height, uint16_t fps);

// Start/stop streaming. start() turns the LED on.
bool pseye_start(pseye_camera *cam);
void pseye_stop(pseye_camera *cam);

// Block up to timeout_ms for a frame. On success, fills rgb (width*height*3
// bytes, BGR order) and returns true. Returns false on timeout/shutdown.
bool pseye_grab_rgb(pseye_camera *cam, uint8_t *rgb, uint32_t timeout_ms);

// Camera info
uint32_t pseye_width(pseye_camera *cam);
uint32_t pseye_height(pseye_camera *cam);
uint16_t pseye_fps(pseye_camera *cam);
bool pseye_streaming(pseye_camera *cam);

// LED
void pseye_set_led(pseye_camera *cam, int on);

// Release the camera (stops streaming, closes USB).
void pseye_close(pseye_camera *cam);

#ifdef __cplusplus
}
#endif

#endif // PSEYE_CAPI_H
