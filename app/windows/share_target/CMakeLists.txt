cmake_minimum_required(VERSION 3.14)
project(share_target LANGUAGES CXX)

# What `jeeves.exe` does when another app shares something with it: read it and
# queue it for the app to take in. Windows Runtime types come from C++/WinRT,
# which reports failure by throwing.
add_library(share_target STATIC
  "share_activation.cpp"
  "share_queue.cpp"
  "share_reader.cpp"
)

# Checks the reader and the queue on Windows. Built only when asked for
# (`--target share_check`), and kept out of the folder that is packed into the
# installer.
add_executable(share_check EXCLUDE_FROM_ALL
  "check/main.cpp"
)
set_target_properties(share_check PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/share_check")

foreach(target share_target share_check)
  apply_standard_settings(${target})
  # C++17 C++/WinRT headers still name the experimental coroutine header, which
  # newer compilers report as deprecated.
  target_compile_definitions(${target} PRIVATE
    "NOMINMAX" "_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS")
endforeach()

target_include_directories(share_target PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(share_target PUBLIC "windowsapp.lib" "ShCore.lib")
target_link_libraries(share_check PRIVATE share_target)
