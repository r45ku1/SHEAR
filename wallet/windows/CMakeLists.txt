# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
# The C and C++ runtime is linked into the wallet and its plugins, not loaded from the Visual
# C++ redistributable: a Windows machine that never installed it opens the wallet all the same
# (order C-1157). CMP0091 lets CMAKE_MSVC_RUNTIME_LIBRARY choose the runtime, and the default
# carries the choice into the plugins' own projects.
cmake_policy(SET CMP0091 NEW)
set(CMAKE_POLICY_DEFAULT_CMP0091 NEW)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
project(shear_wallet LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "shear_wallet")

# Installing copies the support files next to the executable, so that it can
# run in place (instead of a separate bundle as on Linux, so that building and
# running from within Visual Studio works). The prefix is chosen here, before
# anything that can stop a configure: CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT
# is true only on the first configure, so a first configure stopped before this
# point (a missing libsodium.dll, 7 Dec 2026) cached C:/Program Files/shear_wallet
# and every later build installed there (test/cmake_install_prefix_test.dart).
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)

# In-process range prover. Loaded from beside the executable.
set(SHEAR_ADMIT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../crypto/native/admit")
# The Windows release step builds std from source (-Zbuild-std), which needs
# an explicit target: cargo then writes under target/<triple>/release.
if(DEFINED ENV{CARGO_BUILD_TARGET} AND NOT "$ENV{CARGO_BUILD_TARGET}" STREQUAL "")
  set(SHEAR_ADMIT_DLL "${SHEAR_ADMIT_DIR}/target/$ENV{CARGO_BUILD_TARGET}/release/shear_admit.dll")
else()
  set(SHEAR_ADMIT_DLL "${SHEAR_ADMIT_DIR}/target/release/shear_admit.dll")
endif()
add_custom_target(shear_admit_cdylib
  COMMAND cargo build --release --manifest-path "${SHEAR_ADMIT_DIR}/Cargo.toml"
  COMMAND python "${CMAKE_CURRENT_SOURCE_DIR}/../../crypto/native/stamp_admit_pin.py" "${SHEAR_ADMIT_DLL}"
  BYPRODUCTS "${SHEAR_ADMIT_DLL}"
  WORKING_DIRECTORY "${SHEAR_ADMIT_DIR}"
  COMMENT "Building shear_admit.dll"
  VERBATIM
)
add_dependencies(${BINARY_NAME} shear_admit_cdylib)

# ShearHash-v3. Loaded from beside the executable.
set(SHEAR_V3_DLL "${CMAKE_CURRENT_SOURCE_DIR}/../native/shear_v3.dll")
add_custom_target(shear_v3_shared
  COMMAND powershell -NoProfile -ExecutionPolicy Bypass -File "${CMAKE_CURRENT_SOURCE_DIR}/../native/build-shear-v3.ps1"
  BYPRODUCTS "${SHEAR_V3_DLL}"
  COMMENT "Building shear_v3.dll"
  VERBATIM
)
add_dependencies(${BINARY_NAME} shear_v3_shared)

# The pinned libsodium (ristretto255 and AES-256-GCM). The wallet opens it only
# beside the executable; without it every ristretto operation runs in pure
# Dart. Built by crypto/native/build-windows-libsodium.sh, which needs a POSIX
# shell and make, so it is built before this configure rather than from it.
set(SHEAR_LIBSODIUM_DLL "${CMAKE_CURRENT_SOURCE_DIR}/../native/libsodium.dll")
if(NOT EXISTS "${SHEAR_LIBSODIUM_DLL}")
  message(FATAL_ERROR "missing ${SHEAR_LIBSODIUM_DLL}: run crypto/native/build-windows-libsodium.sh "
    "(MSYS2 or Git Bash with a MinGW gcc) before flutter build windows")
endif()

# The new chain's wallet library (note sealing and the wallet's link to a node) and the wallet's
# own prover, the Binius64 program. Both go into the bundle, so the wallet opens with nothing to
# set up or fetch (orders C-1142 and C-1157). Each is built before this configure, with its lock
# file: the library by crypto/native/qr/wallet/build.sh; the prover in
# crypto/native/qr/binius-spend by fetch-binius64.sh and then cargo build --release --locked.
set(SHEAR_QR_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../crypto/native/qr")
# As for shear_admit.dll: with an explicit target cargo writes under target/<triple>/release.
if(DEFINED ENV{CARGO_BUILD_TARGET} AND NOT "$ENV{CARGO_BUILD_TARGET}" STREQUAL "")
  set(SHEAR_QR_OUT "target/$ENV{CARGO_BUILD_TARGET}/release")
else()
  set(SHEAR_QR_OUT "target/release")
endif()
set(SHEAR_QR_WALLET_LIB "${SHEAR_QR_DIR}/wallet/${SHEAR_QR_OUT}/shear_qr_wallet.dll")
set(SHEAR_QR_PROVER "${SHEAR_QR_DIR}/binius-spend/${SHEAR_QR_OUT}/shear-qr-binius-spend.exe")
foreach(SHEAR_QR_BUILT "${SHEAR_QR_WALLET_LIB}" "${SHEAR_QR_PROVER}")
  if(NOT EXISTS "${SHEAR_QR_BUILT}")
    message(FATAL_ERROR "missing ${SHEAR_QR_BUILT}: build it before flutter build "
      "(crypto/native/qr/wallet/build.sh; crypto/native/qr/binius-spend: fetch-binius64.sh, "
      "then cargo build --release --locked)")
  endif()
endforeach()


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. The bundle dir and the install prefix are set at the top of
# this file.

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

install(FILES "${SHEAR_ADMIT_DLL}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

install(FILES "${SHEAR_V3_DLL}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

install(FILES "${SHEAR_LIBSODIUM_DLL}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

install(FILES "${SHEAR_QR_WALLET_LIB}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

# A program, not a library: the wallet starts it as a separate process for each proof.
install(PROGRAMS "${SHEAR_QR_PROVER}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)
