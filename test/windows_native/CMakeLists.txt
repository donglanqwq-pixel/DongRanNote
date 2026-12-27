cmake_minimum_required(VERSION 3.14)
project(notes_native_contract LANGUAGES CXX)
add_executable(notes_system_ocr_test EXCLUDE_FROM_ALL system_ocr_test.cpp ../../windows/runner/system_ocr.cpp)
target_compile_features(notes_system_ocr_test PRIVATE cxx_std_17)
target_compile_definitions(notes_system_ocr_test PRIVATE UNICODE _UNICODE NOMINMAX)
target_compile_options(notes_system_ocr_test PRIVATE /utf-8 /EHsc /W4 /WX)
target_link_libraries(notes_system_ocr_test PRIVATE windowsapp)

add_executable(notes_transfer_test transfer_test.cpp ../../windows/runner/transfer_data.cpp)
target_compile_features(notes_transfer_test PRIVATE cxx_std_17)
target_compile_definitions(notes_transfer_test PRIVATE UNICODE _UNICODE NOMINMAX)
target_compile_options(notes_transfer_test PRIVATE /utf-8 /EHsc /W4 /WX)
target_link_libraries(notes_transfer_test PRIVATE ole32 shell32 shlwapi windowscodecs gdi32 user32)

add_executable(notes_window_placement_test window_placement_test.cpp
  ../../windows/runner/window_placement.cpp)
target_compile_features(notes_window_placement_test PRIVATE cxx_std_17)
target_compile_definitions(notes_window_placement_test PRIVATE UNICODE _UNICODE NOMINMAX)
target_compile_options(notes_window_placement_test PRIVATE /utf-8 /EHsc /W4 /WX)
target_link_libraries(notes_window_placement_test PRIVATE shell32 ole32 user32)

# Optional full host fixture; the existing transfer/geometry tests stay usable
# without generated Flutter Windows artifacts.
if(NOTES_FLUTTER_EPHEMERAL)
  add_executable(notes_window_host_test window_host_test.cpp
    ../../windows/runner/window_placement.cpp
    ../../windows/runner/win32_window.cpp)
  target_compile_features(notes_window_host_test PRIVATE cxx_std_17)
  target_compile_definitions(notes_window_host_test PRIVATE UNICODE _UNICODE NOMINMAX)
  target_compile_options(notes_window_host_test PRIVATE /utf-8 /EHsc /W4 /WX /wd4100)
  target_include_directories(notes_window_host_test PRIVATE "${NOTES_FLUTTER_EPHEMERAL}")
  target_link_libraries(notes_window_host_test PRIVATE shell32 ole32 user32 dwmapi
    "${NOTES_FLUTTER_EPHEMERAL}/flutter_windows.dll.lib")
endif()

# Exercise the real anonymous Target by including desktop_bridge.cpp from the
# fixture. A baseline source is optional and never substitutes for the current.
if(NOTES_FLUTTER_EPHEMERAL)
  foreach(version IN ITEMS current baseline)
    if(version STREQUAL "baseline" AND NOT NOTES_DRAG_BASELINE_SOURCE)
      continue()
    endif()
    set(target notes_drag_target_${version}_test)
    set(bridge_runner "${CMAKE_CURRENT_SOURCE_DIR}/../../windows/runner")
    if(version STREQUAL "baseline")
      get_filename_component(bridge_runner "${NOTES_DRAG_BASELINE_SOURCE}" DIRECTORY)
    endif()
    add_executable(${target} drag_target_test.cpp
      "${bridge_runner}/transfer_data.cpp" "${bridge_runner}/system_ocr.cpp"
      "${NOTES_FLUTTER_EPHEMERAL}/cpp_client_wrapper/standard_codec.cc"
      "${NOTES_FLUTTER_EPHEMERAL}/cpp_client_wrapper/core_implementations.cc")
    target_compile_features(${target} PRIVATE cxx_std_17)
    target_compile_definitions(${target} PRIVATE UNICODE _UNICODE NOMINMAX)
    if(version STREQUAL "baseline")
      target_compile_definitions(${target} PRIVATE "NOTES_BRIDGE_SOURCE=\"${NOTES_DRAG_BASELINE_SOURCE}\"")
    endif()
    target_compile_options(${target} PRIVATE /utf-8 /EHsc /W4 /WX /wd4100)
    target_include_directories(${target} PRIVATE
      "${NOTES_FLUTTER_EPHEMERAL}" "${NOTES_FLUTTER_EPHEMERAL}/cpp_client_wrapper/include"
      "${bridge_runner}")
    target_link_libraries(${target} PRIVATE ole32 shell32 shlwapi windowscodecs gdi32 user32 windowsapp
      "${NOTES_FLUTTER_EPHEMERAL}/flutter_windows.dll.lib")
  endforeach()
endif()
