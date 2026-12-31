cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "linphone_sdk_flutter_linux")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "${PROJECT_NAME}_plugin")

# Use the installed public headers and two actual shared libraries. The
# upstream 5.5.49 CMake exports advertise 5.5.0 and can reject a valid SDK
# because of import-order dependencies among BelleSIP/Belr/BCToolbox.
# The runtime adapter checks the full SDK version before starting a Core.
set(_linphone_search)
if(DEFINED ENV{LINPHONE_SDK_ROOT} AND NOT "$ENV{LINPHONE_SDK_ROOT}" STREQUAL "")
  list(APPEND _linphone_search
    PATHS "$ENV{LINPHONE_SDK_ROOT}" NO_DEFAULT_PATH NO_CMAKE_FIND_ROOT_PATH)
endif()
find_path(LINPHONE_FLUTTER_LINUX_INCLUDE_DIR
  NAMES linphone/linphonecore.h PATH_SUFFIXES include ${_linphone_search})
find_library(LINPHONE_FLUTTER_LINUX_CORE
  NAMES linphone PATH_SUFFIXES "lib/${CMAKE_LIBRARY_ARCHITECTURE}" lib lib64
  ${_linphone_search})
find_library(LINPHONE_FLUTTER_LINUX_BCTOOLBOX
  NAMES bctoolbox PATH_SUFFIXES "lib/${CMAKE_LIBRARY_ARCHITECTURE}" lib lib64
  ${_linphone_search})
if(NOT LINPHONE_FLUTTER_LINUX_INCLUDE_DIR OR NOT LINPHONE_FLUTTER_LINUX_CORE
   OR NOT LINPHONE_FLUTTER_LINUX_BCTOOLBOX
   OR NOT EXISTS "${LINPHONE_FLUTTER_LINUX_INCLUDE_DIR}/bctoolbox/list.h"
   OR NOT EXISTS "${LINPHONE_FLUTTER_LINUX_INCLUDE_DIR}/ortp/ortp.h"
   OR NOT EXISTS "${LINPHONE_FLUTTER_LINUX_INCLUDE_DIR}/mediastreamer2/mscommon.h")
  message(FATAL_ERROR
    "Liblinphone 5.5.49 (Linux development files) is required. "
    "See linphone_sdk_flutter_linux/README.md, install the official tagged SDK "
    "and export LINPHONE_SDK_ROOT to its installation prefix.")
endif()

# The vendor Java SDK can have the same version and soname but requires a JVM.
execute_process(
  COMMAND "${CMAKE_NM}" -D --defined-only "${LINPHONE_FLUTTER_LINUX_CORE}"
  RESULT_VARIABLE _linphone_nm_status
  OUTPUT_VARIABLE _linphone_exports
  ERROR_QUIET
)
if(NOT _linphone_nm_status STREQUAL "0")
  message(FATAL_ERROR "Could not read exports from the selected Liblinphone shared library.")
endif()
if(_linphone_exports MATCHES "[ \t]JNI_OnLoad(@[^ \t\n]*)?([\n]|$)")
  message(FATAL_ERROR "Liblinphone JNI is not a standalone Flutter Linux SDK.")
endif()

add_library(linphone_flutter_linux_sdk INTERFACE)
target_include_directories(linphone_flutter_linux_sdk SYSTEM INTERFACE
  "${LINPHONE_FLUTTER_LINUX_INCLUDE_DIR}")
target_link_libraries(linphone_flutter_linux_sdk INTERFACE
  "${LINPHONE_FLUTTER_LINUX_CORE}" "${LINPHONE_FLUTTER_LINUX_BCTOOLBOX}")

add_library(${PLUGIN_NAME} SHARED "linphone_sdk_flutter_linux_plugin.cc")
apply_standard_settings(${PLUGIN_NAME})
target_compile_features(${PLUGIN_NAME} PRIVATE cxx_std_17)
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_include_directories(${PLUGIN_NAME} INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter PkgConfig::GTK linphone_flutter_linux_sdk ${CMAKE_DL_LIBS})

# The Flutter engine exports a partial unwinder of its own. When the app loads it
# before libgcc_s, C++ uses a mix of both and any exception ends the process,
# including those that Liblinphone throws and catches during a call. Link options
# come before all libraries, so this puts libgcc_s first in the app.
target_link_options(${PLUGIN_NAME} INTERFACE
  "LINKER:--push-state,--no-as-needed,-lgcc_s,--pop-state")

# Require the external SDK installation at runtime as well. Do not silently
# bundle its libraries or modify distribution terms for host applications.
set(${PROJECT_NAME}_bundled_libraries "" PARENT_SCOPE)

option(LINPHONE_SDK_FLUTTER_LINUX_ENABLE_TESTS "Build the Linux native contract test" OFF)
if(LINPHONE_SDK_FLUTTER_LINUX_ENABLE_TESTS)
  add_executable(${PROJECT_NAME}_contract_test "test/native_contract_test.cc")
  apply_standard_settings(${PROJECT_NAME}_contract_test)
  target_compile_features(${PROJECT_NAME}_contract_test PRIVATE cxx_std_17)
  target_link_libraries(${PROJECT_NAME}_contract_test PRIVATE linphone_flutter_linux_sdk)
endif()
