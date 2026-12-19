# libffmpegJNI.so — Media3's JNI bridge (ffmpeg_jni.cc, Apache-2.0, from the
# pinned Media3 tag) linked DYNAMICALLY against our own LGPL FFmpeg shared
# objects (libavcodec.so, libavutil.so, libswresample.so).
#
# Media3's own CMakeLists links FFmpeg statically into the JNI library. We do
# not: LGPL-2.1 § 6 is met most simply when FFmpeg stays a separate, replaceable
# shared object (same rule as the iOS FFmpegBuild). Driven by tools/ffmpeg/build.sh;
# never configured from Gradle.
cmake_minimum_required(VERSION 3.22)
project(ffmpegJNI C CXX)

set(CMAKE_CXX_STANDARD 11)

set(FFMPEG_INSTALL "" CACHE PATH "FFmpeg install prefix for this ABI (include/ + lib/)")
set(MEDIA3_JNI_SOURCE "" CACHE FILEPATH "ffmpeg_jni.cc from the Media3 checkout")
if(NOT FFMPEG_INSTALL OR NOT MEDIA3_JNI_SOURCE)
    message(FATAL_ERROR "FFMPEG_INSTALL and MEDIA3_JNI_SOURCE are required (run tools/ffmpeg/build.sh)")
endif()

foreach(ffmpeg_lib avutil swresample avcodec)
    add_library(${ffmpeg_lib} SHARED IMPORTED)
    set_target_properties(${ffmpeg_lib} PROPERTIES
            IMPORTED_LOCATION "${FFMPEG_INSTALL}/lib/lib${ffmpeg_lib}.so")
endforeach()

find_library(android_log_lib log)

add_library(ffmpegJNI SHARED "${MEDIA3_JNI_SOURCE}")
target_include_directories(ffmpegJNI PRIVATE "${FFMPEG_INSTALL}/include")
set_target_properties(ffmpegJNI PROPERTIES
        CXX_VISIBILITY_PRESET hidden
        VISIBILITY_INLINES_HIDDEN ON)
target_link_libraries(ffmpegJNI
        PRIVATE android
        PRIVATE swresample
        PRIVATE avcodec
        PRIVATE avutil
        PRIVATE ${android_log_lib})

# 16 KB pages (Play: required for 64-bit since Android 15 / TV-G6). Applied to
# every ABI so one rule covers the APK; harmless on 4 KB 32-bit devices.
target_link_options(ffmpegJNI PRIVATE
        "-Wl,-z,max-page-size=16384"
        "-Wl,--no-undefined")

# As in Media3 (NDK >= 23.1, arm64): https://github.com/google/ExoPlayer/issues/9933
if(ANDROID_ABI STREQUAL "arm64-v8a")
    target_link_options(ffmpegJNI PRIVATE "-Wl,-Bsymbolic")
endif()
