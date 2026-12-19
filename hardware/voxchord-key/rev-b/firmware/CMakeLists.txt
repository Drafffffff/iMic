cmake_minimum_required(VERSION 3.20.0)
list(APPEND BOARD_ROOT ${CMAKE_CURRENT_SOURCE_DIR})
find_package(Zephyr REQUIRED HINTS $ENV{ZEPHYR_BASE})
project(voxchord_key_b)
set(common ${CMAKE_CURRENT_SOURCE_DIR}/../../firmware)
target_sources(app PRIVATE main.c ${common}/src/link.c ${common}/src/radio.c)
target_include_directories(app PRIVATE ${common}/src ${CMAKE_CURRENT_BINARY_DIR})
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
             ${common}/../../../shared/iMicLink.swift ${common}/protocol_header.py)
execute_process(COMMAND ${PYTHON_EXECUTABLE} ${common}/protocol_header.py
                ${CMAKE_CURRENT_BINARY_DIR}/link_constants.h COMMAND_ERROR_IS_FATAL ANY)
