# InterviewMate 原生部分（浮窗、快捷键、托盘、输入框、共享隐藏、系统声音录制），装到 exe 旁边，Dart 用 FFI 调用。
cmake_minimum_required(VERSION 3.14)
project(im_native LANGUAGES CXX)

add_library(im_native SHARED im_native.cpp im_audio.cpp)
target_compile_features(im_native PRIVATE cxx_std_17)
# 源文件里有中文：按 UTF-8 编译；miniaudio 有较多警告，不当作错误
target_compile_options(im_native PRIVATE /utf-8 /W3 /EHsc /wd4244 /wd4267)
target_compile_definitions(im_native PRIVATE UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN _CRT_SECURE_NO_WARNINGS)
target_link_libraries(im_native PRIVATE user32 gdi32 shell32 shcore ole32 advapi32)
