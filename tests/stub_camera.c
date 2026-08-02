/*
 * stub_camera.c — fake PS3 Eye for tests.
 *
 * Implements the exact pseye_* symbols from pseye_bridge.swift against a
 * deterministic virtual camera, so the REAL PSEyeServer can be compiled and
 * exercised end-to-end (HTTP, pacing, snapshots, flips, restarts) with no
 * hardware, no libusb, and no camera plugged in.
 *
 * The virtual frame is grayscale: LEFT half black (0x00), RIGHT half white
 * (0xFF). That makes snapshot-flip verification trivial — a horizontally
 * mirrored JPEG must have white on the left and black on the right.
 *
 * Counters are exported so tests can assert camera lifecycle (stop called,
 * LED turned off) exactly like a real device.
 */

#include <stdint.h>
#include <stdbool.h>
#include <string.h>
#include <stdlib.h>

/* --- recorded lifecycle (read by the Swift test harness) --- */
static int    g_open_count = 0;
static int    g_stop_count = 0;
static int    g_close_count = 0;
static int    g_led_on = 0;        /* -1 = unset */
static bool g_grabbed = false;   /* at least one frame delivered */
static bool g_grab_returns = true; /* false = simulate dead camera (no frames) */
static bool g_open_succeeds = true; /* false = simulate camera unplugged */
static uint32_t g_init_w = 0, g_init_h = 0, g_init_fps = 0;

int pseye_test_open_count(void)  { return g_open_count; }
int pseye_test_stop_count(void)  { return g_stop_count; }
int pseye_test_close_count(void) { return g_close_count; }
int pseye_test_led(void)         { return g_led_on; }
int pseye_test_grabbed(void)     { return g_grabbed ? 1 : 0; }
uint32_t pseye_test_init_w(void)   { return g_init_w; }
uint32_t pseye_test_init_h(void)   { return g_init_h; }
uint32_t pseye_test_init_fps(void) { return g_init_fps; }

void pseye_test_reset(void) {
    g_open_count = 0;
    g_stop_count = 0;
    g_close_count = 0;
    g_led_on = -1;
    g_grabbed = false;
    g_grab_returns = true;
    g_init_w = g_init_h = g_init_fps = 0;
}

void pseye_test_set_grab_returns(int v) { g_grab_returns = (v != 0); }
void pseye_test_set_open_succeeds(int v) { g_open_succeeds = (v != 0); }

/* --- pseye_* API (as declared in pseye_bridge.swift) --- */

int32_t pseye_count(void) {
    return 1; /* exactly one camera, always present */
}

void *pseye_open(int32_t index) {
    (void)index;
    if (!g_open_succeeds) return NULL; /* camera unplugged */
    g_open_count++;
    return (void *)0x1; /* any non-NULL token */
}

bool pseye_init(void *cam, uint32_t width, uint32_t height, uint32_t fps) {
    (void)cam;
    g_init_w = width;
    g_init_h = height;
    g_init_fps = fps;
    return true;
}

bool pseye_start(void *cam) {
    (void)cam;
    g_led_on = 1; /* real firmware lights the LED when streaming starts */
    return true;
}

void pseye_stop(void *cam) {
    (void)cam;
    g_stop_count++;
    g_led_on = 0;
}

bool pseye_grab_rgb(void *cam, uint8_t *rgb, uint32_t timeoutMs) {
    (void)cam;
    (void)timeoutMs;
    uint32_t w = g_init_w ? g_init_w : 640;
    uint32_t h = g_init_h ? g_init_h : 480;
    uint32_t mid = w / 2;
    for (uint32_t y = 0; y < h; y++) {
        for (uint32_t x = 0; x < w; x++) {
            uint8_t v = (x < mid) ? 0x00 : 0xFF; /* left black, right white */
            rgb[(y * w + x) * 3 + 0] = v;
            rgb[(y * w + x) * 3 + 1] = v;
            rgb[(y * w + x) * 3 + 2] = v;
        }
    }
    g_grabbed = true;
    return g_grab_returns;
}

uint32_t pseye_width(void *cam) {
    (void)cam;
    return g_init_w ? g_init_w : 640;
}

uint32_t pseye_height(void *cam) {
    (void)cam;
    return g_init_h ? g_init_h : 480;
}

uint16_t pseye_fps(void *cam) {
    (void)cam;
    return g_init_fps ? (uint16_t)g_init_fps : 60;
}

bool pseye_streaming(void *cam) {
    (void)cam;
    return true;
}

void pseye_set_led(void *cam, int32_t on) {
    (void)cam;
    g_led_on = on;
}

void pseye_close(void *cam) {
    (void)cam;
    g_close_count++;
}
