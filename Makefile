# Canonical build/test entry points for pseye-osx-arm64.
#
#   make            == make test: server suite + app smoke (no camera needed)
#   make build      build the PSEyeCam app bundle (server/build.sh)
#   make cli        build the pseye CLI via CMake (needs Homebrew libusb)
#   make clean      remove build artifacts
#
# The server suite compiles the real server against the stub camera — no
# hardware, no libusb. The smoke step (make build) does need Homebrew libusb.

.PHONY: test build cli clean

test:
	./tests/run_tests.sh
	./tests/smoke_app.sh

build:
	./server/build.sh

cli:
	cmake -S . -B build/cli
	cmake --build build/cli

clean:
	rm -rf build
