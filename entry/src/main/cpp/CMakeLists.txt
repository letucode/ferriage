cmake_minimum_required(VERSION 3.5.0)
project(ffmpegbridge)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

include_directories(${CMAKE_CURRENT_SOURCE_DIR}/include)

if(NOT DEFINED OHOS_ARCH)
  set(OHOS_ARCH "arm64-v8a")
endif()

if(OHOS_ARCH STREQUAL "arm64-v8a")
  set(OHOS_DEPS_ARCH "arm64")
else()
  set(OHOS_DEPS_ARCH "x86_64")
endif()

set(FF_INCLUDE ${CMAKE_CURRENT_SOURCE_DIR}/include/libavformat/avformat.h)
set(FF_LIB_DIR ${CMAKE_CURRENT_SOURCE_DIR}/libs/${OHOS_ARCH})
set(DEPS_DIR ${CMAKE_CURRENT_SOURCE_DIR}/prebuilt/${OHOS_ARCH})
set(UNIVERSAL_DIR ${CMAKE_CURRENT_SOURCE_DIR}/prebuilt/universal)

if(EXISTS ${FF_INCLUDE} AND EXISTS ${FF_LIB_DIR}/libavformat.a)
  set(FF_SOURCES ffmpeg_bridge.cpp)
  message(STATUS "ffmpegbridge: FFmpeg libs found, building real bridge (${OHOS_ARCH})")
else()
  set(FF_SOURCES ffmpeg_stub.cpp)
  message(WARNING "ffmpegbridge: FFmpeg libs not found for ${OHOS_ARCH}, building stub bridge")
endif()

add_library(ffmpegbridge SHARED napi_init.cpp avcodec_capability.cpp ${FF_SOURCES})

target_link_libraries(ffmpegbridge PUBLIC libace_napi.z.so libhilog_ndk.z.so
  libnative_media_codecbase.so dl)

if(EXISTS ${FF_INCLUDE} AND EXISTS ${FF_LIB_DIR}/libavformat.a)
  set(FF_LIBS
    ${FF_LIB_DIR}/libavformat.a
    ${FF_LIB_DIR}/libavcodec.a
    ${FF_LIB_DIR}/libavfilter.a
    ${FF_LIB_DIR}/libavdevice.a
    ${FF_LIB_DIR}/libswresample.a
    ${FF_LIB_DIR}/libswscale.a
    ${FF_LIB_DIR}/libavutil.a)

  set(EXTRA_LIBS)
  foreach(lib openh264 aom vpx ogg vorbis kvazaar)
    if(EXISTS ${DEPS_DIR}/${lib}/lib/lib${lib}.a)
      list(APPEND EXTRA_LIBS ${DEPS_DIR}/${lib}/lib/lib${lib}.a)
      include_directories(${DEPS_DIR}/${lib}/include)
    endif()
  endforeach()
  if(EXISTS ${DEPS_DIR}/lame/lib/libmp3lame.a)
    list(APPEND EXTRA_LIBS ${DEPS_DIR}/lame/lib/libmp3lame.a)
    include_directories(${DEPS_DIR}/lame/include)
  endif()
  if(EXISTS ${DEPS_DIR}/vorbis/lib/libvorbisenc.a)
    list(APPEND EXTRA_LIBS ${DEPS_DIR}/vorbis/lib/libvorbisenc.a)
  endif()

  if(EXISTS ${UNIVERSAL_DIR}/openssl/openssl-${OHOS_DEPS_ARCH}/lib/libssl.a)
    list(APPEND EXTRA_LIBS
      ${UNIVERSAL_DIR}/openssl/openssl-${OHOS_DEPS_ARCH}/lib/libssl.a
      ${UNIVERSAL_DIR}/openssl/openssl-${OHOS_DEPS_ARCH}/lib/libcrypto.a)
  endif()
  if(EXISTS ${UNIVERSAL_DIR}/opus/opus-${OHOS_DEPS_ARCH}/lib/libopus.a)
    list(APPEND EXTRA_LIBS ${UNIVERSAL_DIR}/opus/opus-${OHOS_DEPS_ARCH}/lib/libopus.a)
  endif()
  if(EXISTS ${UNIVERSAL_DIR}/dav1d/dav1d-${OHOS_DEPS_ARCH}/lib/libdav1d.a)
    list(APPEND EXTRA_LIBS ${UNIVERSAL_DIR}/dav1d/dav1d-${OHOS_DEPS_ARCH}/lib/libdav1d.a)
  endif()

  target_link_libraries(ffmpegbridge PUBLIC
    -Wl,--start-group
    ${FF_LIBS}
    ${EXTRA_LIBS}
    -Wl,--end-group
    z
    dl
    m
    pthread)
endif()
