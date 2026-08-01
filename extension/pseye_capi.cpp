//
//  pseye_capi.cpp — C shim over ps3eye.cpp.
//  SPDX-License-Identifier: GPL-2.0-or-later  (see LICENSE and NOTICE)
//
#include "pseye_capi.h"

#include <memory>
#include <vector>

#include "ps3eye.h"

struct pseye_camera {
    std::shared_ptr<ps3eye::PS3EYECam> cam;
    uint32_t width;
    uint32_t height;
    uint16_t fps;
};

int pseye_count(void) {
    auto &devs = ps3eye::PS3EYECam::getDevices(true);
    return (int)devs.size();
}

pseye_camera *pseye_open(int index) {
    auto &devs = ps3eye::PS3EYECam::getDevices(true);
    if (index < 0 || index >= (int)devs.size()) {
        return NULL;
    }
    pseye_camera *c = new pseye_camera();
    c->cam = devs[index];
    c->width = 0;
    c->height = 0;
    c->fps = 0;
    return c;
}

bool pseye_init(pseye_camera *c, uint32_t width, uint32_t height, uint16_t fps) {
    if (!c || !c->cam) return false;
    if (!c->cam->init(width, height, fps, ps3eye::PS3EYECam::EOutputFormat::RGB)) {
        return false;
    }
    c->width = c->cam->getWidth();
    c->height = c->cam->getHeight();
    c->fps = c->cam->getFrameRate();
    return true;
}

bool pseye_start(pseye_camera *c) {
    if (!c || !c->cam) return false;
    c->cam->start();
    c->cam->setLED(1);
    return c->cam->isStreaming();
}

void pseye_stop(pseye_camera *c) {
    if (!c || !c->cam) return;
    c->cam->stop();
    c->cam->setLED(0);
}

bool pseye_grab_rgb(pseye_camera *c, uint8_t *rgb, uint32_t timeout_ms) {
    if (!c || !c->cam || !rgb) return false;
    return c->cam->getFrameTimed(rgb, timeout_ms);
}

uint32_t pseye_width(pseye_camera *c) { return c ? c->width : 0; }
uint32_t pseye_height(pseye_camera *c) { return c ? c->height : 0; }
uint16_t pseye_fps(pseye_camera *c) { return c ? c->fps : 0; }
bool pseye_streaming(pseye_camera *c) { return c && c->cam && c->cam->isStreaming(); }

void pseye_set_led(pseye_camera *c, int on) {
    if (!c || !c->cam) return;
    c->cam->setLED(on);
}

void pseye_close(pseye_camera *c) {
    if (!c) return;
    if (c->cam) {
        c->cam->stop();
        c->cam->setLED(0);
        c->cam.reset();
    }
    delete c;
}
