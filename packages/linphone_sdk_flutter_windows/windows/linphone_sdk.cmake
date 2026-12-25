set(_linphone_windows_version "5.5.49")
set(_linphone_windows_archive
    "linphone-sdk-win64-${_linphone_windows_version}.zip")
set(_linphone_windows_url
    "https://download.linphone.org/releases/windows/sdk/${_linphone_windows_archive}")
set(_linphone_windows_sha256 "344739b49a92f1c4be63a20b3eb6b6f65ca37e9dfec804b6730b0b1c688325e8")

# Use the exact upstream SDK supplied offline or fetch it with checksum checking.
set(LINPHONE_WINDOWS_SDK_ROOT "" CACHE PATH
    "Extracted official 5.5.49 win64 SDK directory (the directory with include/, lib/, bin/, share/)")
option(LINPHONE_WINDOWS_SDK_DOWNLOAD "Download the pinned SDK if no SDK root is supplied" ON)
set(_linphone_windows_prefix "${LINPHONE_WINDOWS_SDK_ROOT}")
if(NOT _linphone_windows_prefix AND DEFINED ENV{LINPHONE_WINDOWS_SDK_ROOT})
  file(TO_CMAKE_PATH "$ENV{LINPHONE_WINDOWS_SDK_ROOT}" _linphone_windows_prefix)
endif()

if(NOT _linphone_windows_prefix)
  if(NOT LINPHONE_WINDOWS_SDK_DOWNLOAD)
    message(FATAL_ERROR
      "Set LINPHONE_WINDOWS_SDK_ROOT to the extracted win64 Linphone SDK, or enable LINPHONE_WINDOWS_SDK_DOWNLOAD.")
  endif()
  set(_linphone_windows_cache
      "${CMAKE_BINARY_DIR}/linphone-sdk-cache/${_linphone_windows_version}")
  file(MAKE_DIRECTORY "${_linphone_windows_cache}")
  set(_linphone_windows_zip "${_linphone_windows_cache}/${_linphone_windows_archive}")
  set(_linphone_windows_prefix "${_linphone_windows_cache}/linphone-sdk/win64")
  set(_linphone_windows_marker "${_linphone_windows_cache}/verified.sha256")
  set(_linphone_cached_hash "")
  if(EXISTS "${_linphone_windows_marker}")
    file(READ "${_linphone_windows_marker}" _linphone_cached_hash)
    string(STRIP "${_linphone_cached_hash}" _linphone_cached_hash)
  endif()
  if(NOT _linphone_cached_hash STREQUAL _linphone_windows_sha256 OR
     NOT EXISTS "${_linphone_windows_prefix}/lib/liblinphone.lib" OR
     NOT EXISTS "${_linphone_windows_prefix}/lib/bctoolbox.lib")
    set(_archive_hash "")
    if(EXISTS "${_linphone_windows_zip}")
      file(SHA256 "${_linphone_windows_zip}" _archive_hash)
    endif()
    if(NOT _archive_hash STREQUAL _linphone_windows_sha256)
      message(STATUS "Downloading pinned Liblinphone ${_linphone_windows_version} for Windows x64")
      file(DOWNLOAD "${_linphone_windows_url}" "${_linphone_windows_zip}"
        TLS_VERIFY ON
        EXPECTED_HASH "SHA256=${_linphone_windows_sha256}"
        TIMEOUT 1200 INACTIVITY_TIMEOUT 120
        STATUS _download_status
        SHOW_PROGRESS
      )
      list(GET _download_status 0 _download_code)
      if(NOT _download_code EQUAL 0)
        list(GET _download_status 1 _download_error)
        message(FATAL_ERROR "Unable to download Liblinphone: ${_download_error}")
      endif()
    endif()
    execute_process(
      COMMAND "${CMAKE_COMMAND}" -E tar xf "${_linphone_windows_zip}"
        linphone-sdk/win64/bin
        linphone-sdk/win64/include
        linphone-sdk/win64/lib/liblinphone.lib
        linphone-sdk/win64/lib/bctoolbox.lib
        linphone-sdk/win64/lib/mediastreamer/plugins/libmswasapi.dll
        linphone-sdk/win64/lib/mediastreamer/plugins/libmswebrtc.dll
        linphone-sdk/win64/share/belr
        linphone-sdk/win64/share/linphone
        linphone-sdk/win64/share/sounds
        linphone-sdk/win64/share/doc/linphone-sdk/LICENSE.md
        linphone-sdk/win64/share/version.txt
      WORKING_DIRECTORY "${_linphone_windows_cache}"
      RESULT_VARIABLE _extract_result
    )
    if(NOT _extract_result EQUAL 0)
      message(FATAL_ERROR "Could not extract the checksum-verified Liblinphone SDK.")
    endif()
    file(WRITE "${_linphone_windows_marker}" "${_linphone_windows_sha256}\n")
  endif()
endif()

# The SDK's current Win64 runtime modules; exclude its tests and managed wrapper.
set(_linphone_runtime_names
  bctoolbox.dll belcard.dll belle-sip.dll belr.dll bv16.dll bzrtp.dll
  decaf.dll gsm.dll hidapi.dll jpeg62.dll jsoncpp.dll liblinphone.dll lime.dll
  mbedcrypto.dll mbedtls.dll mbedx509.dll mediastreamer2.dll opus.dll ortp.dll
  soci_core_4_0.dll soci_sqlite3_4_0.dll speex.dll speexdsp.dll sqlite3.dll
  srtp2.dll turbojpeg.dll xerces-c.dll xml2.dll yuv.dll zlib1.dll ZXing.dll
)
set(_linphone_required_entries
  include/linphone/linphonecore.h lib/liblinphone.lib lib/bctoolbox.lib
  lib/mediastreamer/plugins/libmswasapi.dll
  lib/mediastreamer/plugins/libmswebrtc.dll
  share/belr/grammars/sip_grammar.belr
  share/linphone/rootca.pem share/sounds/linphone/ringback.wav
  share/doc/linphone-sdk/LICENSE.md share/version.txt
)
set(_linphone_windows_dlls "")
foreach(_name IN LISTS _linphone_runtime_names)
  list(APPEND _linphone_required_entries "bin/${_name}")
  list(APPEND _linphone_windows_dlls "${_linphone_windows_prefix}/bin/${_name}")
endforeach()
foreach(_entry IN LISTS _linphone_required_entries)
  if(NOT EXISTS "${_linphone_windows_prefix}/${_entry}")
    message(FATAL_ERROR
      "Expected ${_entry} in the official win64 Liblinphone ${_linphone_windows_version} SDK at ${_linphone_windows_prefix}.")
  endif()
endforeach()
# The upstream version file records 5.5.0 (ABI family), even for 5.5.49.
# The exact version is established by the archive checksum above; callers
# supplying an extracted SDK are responsible for verifying that same archive.
file(STRINGS "${_linphone_windows_prefix}/share/version.txt"
  _linphone_version_provenance REGEX "^LINPHONE_VERSION=5\\.5\\.0$")
if(NOT _linphone_version_provenance)
  message(FATAL_ERROR "Expected the upstream Liblinphone 5.5 ABI family.")
endif()
file(SHA256 "${_linphone_windows_prefix}/bin/liblinphone.dll" _linphone_windows_core_hash)
if(NOT _linphone_windows_core_hash STREQUAL
    "8f99103f8e48c1d99eea16ca357e2df2dbdb36bf560fac181ca31abcc048fa94")
  message(FATAL_ERROR "The Windows liblinphone.dll is not the pinned 5.5.49 build.")
endif()
