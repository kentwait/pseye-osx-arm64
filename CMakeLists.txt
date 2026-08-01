cmake_minimum_required(VERSION 3.20)
project(pseye CXX)

set(CMAKE_CXX_STANDARD 11)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

# libusb from Homebrew (arm64)
find_path(LIBUSB_INCLUDE_DIR libusb-1.0/libusb.h
  HINTS /opt/homebrew/include /usr/local/include /usr/include)
find_library(LIBUSB_LIBRARY NAMES usb-1.0 libusb-1.0
  HINTS /opt/homebrew/lib /usr/local/lib /usr/lib)

if(NOT LIBUSB_INCLUDE_DIR OR NOT LIBUSB_LIBRARY)
  message(FATAL_ERROR "libusb not found. Install with: brew install libusb")
endif()

add_executable(pseye
  src/main.cpp
  src/ps3eye.cpp
)
target_include_directories(pseye PRIVATE ${LIBUSB_INCLUDE_DIR} ${LIBUSB_INCLUDE_DIR}/libusb-1.0 src)
target_link_libraries(pseye PRIVATE ${LIBUSB_LIBRARY} pthread)
