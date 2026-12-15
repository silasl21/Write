#include $(call all-subdir-makefiles)

# Note that symlinking source dirs is a terrible idea which can create a huge mess when trying to open files,
#  esp. when debugging
WRITE_ROOT := $(call my-dir)/../../../../../..
ifneq ($(wildcard $(WRITE_ROOT)/syncscribble/android/.sdl-android/Android.mk),)
  SDL_ANDROID_DIR := $(WRITE_ROOT)/syncscribble/android/.sdl-android
else
  SDL_ANDROID_DIR := $(WRITE_ROOT)/SDL
endif
include $(SDL_ANDROID_DIR)/Android.mk
include $(WRITE_ROOT)/syncscribble/Makefile
