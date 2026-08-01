// pseye CLI: enumerate PS3 Eye cameras, capture frames to PNG, benchmark FPS.
// Usage:
//   pseye list
//   pseye snap [--width 640|320] [--fps 60|120] [--count N] [--out DIR]
//   pseye bench [--width 640|320] [--fps 60|120] [--seconds S]
// SPDX-License-Identifier: GPL-2.0-or-later  (see LICENSE and NOTICE)
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <chrono>
#include <thread>

#include "ps3eye.h"
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"

static void usage(const char* argv0) {
    fprintf(stderr,
        "pseye - PS3 Eye camera grabber (macOS arm64)\n"
        "\n"
        "Usage:\n"
        "  %s list                          enumerate cameras\n"
        "  %s snap [opts]                   capture frames to PNG files\n"
        "  %s bench [opts]                  measure achieved frame rate\n"
        "\n"
        "Options:\n"
        "  --width 640|320    resolution (default 640)\n"
        "  --fps N            target fps, e.g. 60, 75, 120, 125, 150, 187 (default 60)\n"
        "  --count N          frames to capture (default 3)\n"
        "  --seconds S        bench duration in seconds (default 3)\n"
        "  --out DIR          output directory for snap (default .)\n",
        argv0, argv0, argv0);
}

static bool parse_uint(const char* s, unsigned* out) {
    char* end = nullptr;
    unsigned long v = strtoul(s, &end, 10);
    if (end == s || *end != '\0') return false;
    *out = (unsigned)v;
    return true;
}

int main(int argc, char** argv) {
    std::string cmd = argc > 1 ? argv[1] : "";
    if (cmd.empty() || cmd == "-h" || cmd == "--help") { usage(argv[0]); return cmd.empty() ? 1 : 0; }

    // parse common options
    unsigned width = 640, fps = 60, count = 3, seconds = 3;
    std::string outdir = ".";
    for (int i = 2; i < argc; i++) {
        std::string a = argv[i];
        auto next = [&]() -> const char* { return (i + 1 < argc) ? argv[++i] : nullptr; };
        if (a == "--width") { const char* v = next(); if (!v || !parse_uint(v, &width) || (width != 640 && width != 320)) { fprintf(stderr, "bad --width\n"); return 1; } }
        else if (a == "--fps") { const char* v = next(); if (!v || !parse_uint(v, &fps)) { fprintf(stderr, "bad --fps\n"); return 1; } }
        else if (a == "--count") { const char* v = next(); if (!v || !parse_uint(v, &count)) { fprintf(stderr, "bad --count\n"); return 1; } }
        else if (a == "--seconds") { const char* v = next(); if (!v || !parse_uint(v, &seconds)) { fprintf(stderr, "bad --seconds\n"); return 1; } }
        else if (a == "--out") { const char* v = next(); if (!v) { fprintf(stderr, "bad --out\n"); return 1; } outdir = v; }
        else { fprintf(stderr, "unknown arg: %s\n", a.c_str()); return 1; }
    }

    auto& devs = ps3eye::PS3EYECam::getDevices(true);
    if (devs.empty()) {
        fprintf(stderr, "No PS3 Eye camera found. Is it plugged in?\n");
        return 1;
    }
    printf("Found %zu PS3 Eye camera(s)\n", devs.size());

    if (cmd == "list") {
        for (size_t i = 0; i < devs.size(); i++) {
            char path[64] = {0};
            devs[i]->getUSBPortPath(path, sizeof(path));
            printf("  [%zu] USB port: %s\n", i, path);
        }
        return 0;
    }

    // open the first camera
    auto cam = devs[0];
    unsigned height = (width == 640) ? 480 : 240;

    if (!cam->init(width, height, (uint16_t)fps, ps3eye::PS3EYECam::EOutputFormat::RGB)) {
        fprintf(stderr, "camera init failed\n");
        return 1;
    }
    printf("Initialized %ux%u, actual fps %u\n", cam->getWidth(), cam->getHeight(), cam->getFrameRate());

    if (cmd == "snap") {
        cam->start();
        std::vector<uint8_t> frame(cam->getWidth() * cam->getHeight() * 3);
        for (unsigned n = 0; n < count; n++) {
            cam->getFrame(frame.data());
            char path[512];
            snprintf(path, sizeof(path), "%s/frame_%02u_%ux%u.png", outdir.c_str(), n, cam->getWidth(), cam->getHeight());
            if (!stbi_write_png(path, cam->getWidth(), cam->getHeight(), 3, frame.data(), cam->getWidth() * 3)) {
                fprintf(stderr, "failed to write %s\n", path);
                cam->stop();
                ps3eye::PS3EYECam::shutdown(); // must run before static libusb teardown
                return 1;
            }
            printf("wrote %s\n", path);
        }
        cam->stop();
        ps3eye::PS3EYECam::shutdown(); // release cameras before static libusb teardown
        return 0;
    }

    if (cmd == "bench") {
        cam->start();
        std::vector<uint8_t> frame(cam->getWidth() * cam->getHeight() * 3);
        auto t0 = std::chrono::steady_clock::now();
        unsigned long frames = 0;
        auto deadline = t0 + std::chrono::seconds(seconds);
        // warm up
        cam->getFrame(frame.data());
        while (std::chrono::steady_clock::now() < deadline) {
            cam->getFrame(frame.data());
            frames++;
        }
        auto t1 = std::chrono::steady_clock::now();
        double dt = std::chrono::duration<double>(t1 - t0).count();
        printf("Captured %lu frames in %.3fs -> %.2f fps (requested %u fps)\n", frames, dt, frames / dt, fps);
        cam->stop();
        ps3eye::PS3EYECam::shutdown(); // release cameras before static libusb teardown
        return 0;
    }

    usage(argv[0]);
    return 1;
}
