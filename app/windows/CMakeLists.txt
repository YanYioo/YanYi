# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(localsend_app LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "localsend_app")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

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


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")
find_program(ASSIST_CSC csc.exe PATHS "$ENV{WINDIR}/Microsoft.NET/Framework64/v4.0.30319" REQUIRED)
add_library(AvcEncoder SHARED assist/AvcEncoder.cpp)
target_link_libraries(AvcEncoder PRIVATE mfplat mfuuid wmcodecdspuuid ole32 strmiids uuid)
target_compile_features(AvcEncoder PRIVATE cxx_std_17)
install(TARGETS AvcEncoder RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)
set(ASSIST_HOST "${CMAKE_CURRENT_BINARY_DIR}/AttendedHost.exe")
add_custom_command(OUTPUT "${ASSIST_HOST}"
  COMMAND "${ASSIST_CSC}" /nologo /target:winexe "/out:${ASSIST_HOST}" "/lib:$ENV{WINDIR}/Microsoft.NET/Framework64/v4.0.30319/WPF" /reference:UIAutomationClient.dll /reference:UIAutomationTypes.dll /reference:WindowsBase.dll /reference:System.Windows.Forms.dll /reference:System.Drawing.dll "${CMAKE_CURRENT_SOURCE_DIR}/assist/AttendedHost.cs" "${CMAKE_CURRENT_SOURCE_DIR}/assist/YanYiText.cs"
  DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/assist/AttendedHost.cs" "${CMAKE_CURRENT_SOURCE_DIR}/assist/YanYiText.cs" VERBATIM)
add_custom_target(attended_host ALL DEPENDS "${ASSIST_HOST}")
add_dependencies(attended_host AvcEncoder)
add_dependencies(${BINARY_NAME} attended_host)
include(FetchContent)
FetchContent_Declare(editor_webview
  URL "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/1.0.2903.40/microsoft.web.webview2.1.0.2903.40.nupkg"
  URL_HASH SHA256=ef128016dd1e51c59178c827ed5b8aa3322c57afa8675d930f8109505542ad74)
FetchContent_MakeAvailable(editor_webview)
set(EDITOR_CORE "${editor_webview_SOURCE_DIR}/lib/net462/Microsoft.Web.WebView2.Core.dll")
set(EDITOR_FORMS "${editor_webview_SOURCE_DIR}/lib/net462/Microsoft.Web.WebView2.WinForms.dll")
set(EDITOR_EXE "${CMAKE_CURRENT_BINARY_DIR}/GkmeEditor.exe")
add_custom_command(OUTPUT "${EDITOR_EXE}"
  COMMAND "${ASSIST_CSC}" /nologo /target:winexe /platform:x64 "/out:${EDITOR_EXE}"
    /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.Management.dll
    "/reference:${EDITOR_CORE}" "/reference:${EDITOR_FORMS}" "${CMAKE_CURRENT_SOURCE_DIR}/assist/GkmeEditor.cs" "${CMAKE_CURRENT_SOURCE_DIR}/assist/NativeGamepad.cs" "${CMAKE_CURRENT_SOURCE_DIR}/assist/GamepadConnections.cs" "${CMAKE_CURRENT_SOURCE_DIR}/assist/GamepadDriverReply.cs" "${CMAKE_CURRENT_SOURCE_DIR}/assist/GamepadText.cs" "${CMAKE_CURRENT_SOURCE_DIR}/assist/YanYiText.cs"
  DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/assist/GkmeEditor.cs" "${CMAKE_CURRENT_SOURCE_DIR}/assist/NativeGamepad.cs" "${CMAKE_CURRENT_SOURCE_DIR}/assist/GamepadConnections.cs" "${CMAKE_CURRENT_SOURCE_DIR}/assist/GamepadDriverReply.cs" "${CMAKE_CURRENT_SOURCE_DIR}/assist/GamepadText.cs" "${CMAKE_CURRENT_SOURCE_DIR}/assist/YanYiText.cs" "${EDITOR_CORE}" "${EDITOR_FORMS}" VERBATIM)
add_custom_target(gkme_editor ALL DEPENDS "${EDITOR_EXE}")
add_dependencies(${BINARY_NAME} gkme_editor)
install(FILES "${EDITOR_EXE}" "${EDITOR_CORE}" "${EDITOR_FORMS}" "${editor_webview_SOURCE_DIR}/runtimes/win-x64/native/WebView2Loader.dll"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
install(FILES "${editor_webview_SOURCE_DIR}/LICENSE.txt" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" RENAME WebView2-LICENSE.txt COMPONENT Runtime)
install(FILES "${ASSIST_HOST}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
install(DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/gamepad_host/" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}/GamepadHost" COMPONENT Runtime)

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES
  "${BINARY_NAME}.exe.manifest"
  "localsend_msix_helper.msix"
  "install_msix_helper.ps1"
  DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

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
