cmake_minimum_required(VERSION 3.20.0)
find_package(Zephyr REQUIRED HINTS $ENV{ZEPHYR_BASE})
project(voxchord_key)
target_sources(app PRIVATE src/main.c src/link.c src/radio.c)

set(link_source ${CMAKE_CURRENT_SOURCE_DIR}/../../../shared/iMicLink.swift)
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${link_source} protocol_header.py)
execute_process(COMMAND ${PYTHON_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/protocol_header.py
                ${CMAKE_CURRENT_BINARY_DIR}/link_constants.h COMMAND_ERROR_IS_FATAL ANY)
target_include_directories(app PRIVATE ${CMAKE_CURRENT_BINARY_DIR})
