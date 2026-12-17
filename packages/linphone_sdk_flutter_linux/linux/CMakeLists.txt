cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "linphone_sdk_flutter_linux")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "${PROJECT_NAME}_plugin")

# The host installs the exact standalone SDK with tool/build_sdk_linux.sh.
# Neither CMake configuration nor a pub install downloads native binaries.
if(DEFINED ENV{LINPHONE_SDK_ROOT} AND NOT "$ENV{LINPHONE_SDK_ROOT}" STREQUAL "")
  list(INSERT CMAKE_PREFIX_PATH 0 "$ENV{LINPHONE_SDK_ROOT}")
endif()
find_package(LibLinphone 5.5.49 EXACT CONFIG QUIET)
if(NOT LibLinphone_FOUND OR NOT TARGET liblinphone)
  message(FATAL_ERROR
    "Liblinphone 5.5.49 (Linux development files) is required. "
    "See linphone_sdk_flutter_linux/README.md, install the official tagged SDK "
    "and export LINPHONE_SDK_ROOT to its installation prefix.")
endif()

add_library(${PLUGIN_NAME} SHARED "linphone_sdk_flutter_linux_plugin.cc")
apply_standard_settings(${PLUGIN_NAME})
target_compile_features(${PLUGIN_NAME} PRIVATE cxx_std_17)
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_include_directories(${PLUGIN_NAME} INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter PkgConfig::GTK liblinphone)

# Require the external SDK installation at runtime as well. Do not silently
# bundle its libraries or modify distribution terms for host applications.
set(${PROJECT_NAME}_bundled_libraries "" PARENT_SCOPE)

option(LINPHONE_SDK_FLUTTER_LINUX_ENABLE_TESTS "Build the Linux native contract test" OFF)
if(LINPHONE_SDK_FLUTTER_LINUX_ENABLE_TESTS)
  add_executable(${PROJECT_NAME}_contract_test "test/native_contract_test.cc")
  apply_standard_settings(${PROJECT_NAME}_contract_test)
  target_compile_features(${PROJECT_NAME}_contract_test PRIVATE cxx_std_17)
  target_link_libraries(${PROJECT_NAME}_contract_test PRIVATE liblinphone)
endif()
