cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "linphone_sdk_flutter_windows")
project(${PROJECT_NAME} LANGUAGES CXX)

# Windows x64 desktop is intentionally the only Windows target in this release.
if(NOT MSVC OR NOT CMAKE_SYSTEM_NAME STREQUAL "Windows" OR
   NOT CMAKE_SIZEOF_VOID_P EQUAL 8 OR
   NOT CMAKE_VS_PLATFORM_NAME STREQUAL "x64")
  message(FATAL_ERROR
    "linphone_sdk_flutter_windows requires the Visual Studio Windows x64 target."
  )
endif()

include("${CMAKE_CURRENT_LIST_DIR}/linphone_sdk.cmake")

set(PLUGIN_NAME "${PROJECT_NAME}_plugin")
add_library(${PLUGIN_NAME} SHARED
  linphone_sdk_flutter_windows_plugin.cpp
  include/linphone_sdk_flutter_windows/linphone_sdk_flutter_windows_plugin_c_api.h
)
apply_standard_settings(${PLUGIN_NAME})
# Flutter 3.50's Windows client wrapper streams unique_ptr details (C++20).
target_compile_features(${PLUGIN_NAME} PRIVATE cxx_std_20)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL NOMINMAX)
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include"
)
target_include_directories(${PLUGIN_NAME} SYSTEM PRIVATE
  "${_linphone_windows_prefix}/include"
)
find_library(_linphone_windows_bctoolbox
  NAMES bctoolbox libbctoolbox PATHS "${_linphone_windows_prefix}/lib"
  NO_DEFAULT_PATH)
if(NOT _linphone_windows_bctoolbox)
  message(FATAL_ERROR "Pinned Liblinphone BCToolbox import library is missing.")
endif()
target_link_libraries(${PLUGIN_NAME} PRIVATE
  "${_linphone_windows_bctoolbox}"
  flutter flutter_wrapper_plugin user32
  "${_linphone_windows_prefix}/lib/liblinphone.lib"
)

# Flutter copies this list to the directory containing the executable.
set(${PROJECT_NAME}_bundled_libraries "${_linphone_windows_dlls}" PARENT_SCOPE)

# Flutter's default install prefix is a generator expression. Relative
# destinations can leave that expression literal in cmake_install.cmake.
# Match the runner template's explicit bundle destination.
if(DEFINED BINARY_NAME AND TARGET "${BINARY_NAME}")
  set(_linphone_windows_bundle "$<TARGET_FILE_DIR:${BINARY_NAME}>")
else()
  set(_linphone_windows_bundle "${CMAKE_INSTALL_PREFIX}")
endif()
install(DIRECTORY
  "${_linphone_windows_prefix}/share/belr"
  "${_linphone_windows_prefix}/share/linphone"
  "${_linphone_windows_prefix}/share/sounds"
  DESTINATION "${_linphone_windows_bundle}/share" COMPONENT Runtime
)
install(FILES
  "${_linphone_windows_prefix}/lib/mediastreamer/plugins/libmswasapi.dll"
  DESTINATION "${_linphone_windows_bundle}/lib/mediastreamer/plugins" COMPONENT Runtime
)
# The SDK loads every plugin in its plugin directory. This one is compiled for
# AVX2, so the adapter loads it from its own directory after a processor check.
install(FILES
  "${_linphone_windows_prefix}/lib/mediastreamer/plugins/libmswebrtc.dll"
  DESTINATION "${_linphone_windows_bundle}/lib/mediastreamer/plugins-avx2" COMPONENT Runtime
)
# Releases up to 5.5.49-rc.3 left a copy in the plugin directory of the bundle.
install(CODE
  "file(REMOVE \"${_linphone_windows_bundle}/lib/mediastreamer/plugins/libmswebrtc.dll\")"
  COMPONENT Runtime
)
install(FILES
  "${_linphone_windows_prefix}/share/doc/linphone-sdk/LICENSE.md"
  DESTINATION "${_linphone_windows_bundle}/share/licenses/linphone-sdk" COMPONENT Runtime
)
