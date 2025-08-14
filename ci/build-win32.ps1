# CI build script for mpv on Windows.
#
# Fetches AMF headers, sets up custom Meson wraps for deps that need special
# CMake flags (shaderc, SPIRV-Cross, Vulkan-Loader, libjxl, aom, subrandr),
# generates wrap-git files for the simpler deps, then runs meson setup.
#
# Flags:
#   -Build   Run the ninja build step after the meson setup.

param(
    [switch]$Build
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $true
Set-StrictMode -Version Latest


# -------- AMF Headers --------

function Initialize-AmfHeaders {
    $amfVersion = "1.5.0"
    $amfUrl = "https://github.com/GPUOpen-LibrariesAndSDKs/AMF/releases/download/v$amfVersion/AMF-headers-v$amfVersion.tar.gz"
    $amfArchive = "AMF-headers-v$amfVersion.tar.gz"
    $amfLocalPath = "$subprojects/amf-headers"
    if (-not (Test-Path $amfArchive)) {
        Invoke-WebRequest -Uri $amfUrl -OutFile $amfArchive
    }
    if (-not (Test-Path "$amfLocalPath/AMF")) {
        New-Item -Path $amfLocalPath -ItemType Directory -Force | Out-Null
        tar -xzf $amfArchive --strip-components=1 -C $amfLocalPath
    }
    return Resolve-Path $amfLocalPath
}


# -------- shaderc --------

function Initialize-Shaderc {
    # Wrap shaderc to run git-sync-deps and patch unsupported generator expression
    # This also allows us to link statically
    if (-not (Test-Path "$subprojects/shaderc_cmake")) {
        git clone https://github.com/google/shaderc --depth 1 $subprojects/shaderc_cmake
        Set-Content -Path "$subprojects/shaderc_cmake/p.diff" -Value @'
diff --git a/third_party/CMakeLists.txt b/third_party/CMakeLists.txt
index 9e9d8b1..fecab91 100644
--- a/third_party/CMakeLists.txt
+++ b/third_party/CMakeLists.txt
@@ -92,7 +92,11 @@ if (NOT TARGET glslang)
       # Glslang tests are off by default. Turn them on if testing Shaderc.
       set(GLSLANG_TESTS ON)
     endif()
-    set(GLSLANG_ENABLE_INSTALL $<NOT:${SKIP_GLSLANG_INSTALL}>)
+    if (SKIP_GLSLANG_INSTALL)
+      set(GLSLANG_ENABLE_INSTALL OFF)
+    else()
+      set(GLSLANG_ENABLE_INSTALL ON)
+    endif()
     set(ENABLE_HLSL "${SHADERC_ENABLE_HLSL}")
     add_subdirectory(${SHADERC_GLSLANG_DIR} glslang)
   endif()
'@
        git -C $subprojects/shaderc_cmake apply --ignore-whitespace p.diff
    }
    if (-not (Test-Path "$subprojects/shaderc")) {
        New-Item -Path "$subprojects/shaderc" -ItemType Directory | Out-Null
    }
    Set-Content -Path "$subprojects/shaderc/meson.build" -Value @"
project('shaderc', 'cpp', version: '2024.1')

python = find_program('python3')
run_command(python, '../shaderc_cmake/utils/git-sync-deps', check: true)

# Pre-generate build-version.inc for SPIRV-Tools. Meson's cmake module doesn't
# support CMake's OBJECT_DEPENDS source file property, so the custom command
# that generates this file is never triggered.
# https://github.com/mesonbuild/meson/issues/9062
run_command(python,
    '../shaderc_cmake/third_party/spirv-tools/utils/update_build_version.py',
    '../shaderc_cmake/third_party/spirv-tools/CHANGES',
    '../shaderc_cmake/third_party/spirv-tools/build-version.inc',
    check: true)

cmake = import('cmake')
opts = cmake.subproject_options()
opts.add_cmake_defines({
    'CMAKE_MSVC_RUNTIME_LIBRARY': 'MultiThreaded',
    'CMAKE_POLICY_DEFAULT_CMP0091': 'NEW',
    'SHADERC_SKIP_INSTALL': 'ON',
    'SHADERC_SKIP_TESTS': 'ON',
    'SHADERC_SKIP_EXAMPLES': 'ON',
    'SHADERC_SKIP_COPYRIGHT_CHECK': 'ON'
})
shaderc_proj = cmake.subproject('shaderc_cmake', options: opts)
shaderc_dep = declare_dependency(dependencies: [
    shaderc_proj.dependency('shaderc'),
    shaderc_proj.dependency('shaderc_util'),
    shaderc_proj.dependency('SPIRV-Tools-static'),
    shaderc_proj.dependency('SPIRV-Tools-opt'),
    shaderc_proj.dependency('glslang'),
])
meson.override_dependency('shaderc', shaderc_dep)
"@
}


# -------- SPIRV-Cross --------

function Initialize-SpirvCross {
    # Manually wrap spirv-cross for CMAKE_MSVC_RUNTIME_LIBRARY option
    # This also allows us to link statically
    if (-not (Test-Path "$subprojects/spirv-cross-c-shared")) {
        New-Item -Path "$subprojects/spirv-cross-c-shared" -ItemType Directory | Out-Null
    }
    Set-Content -Path "$subprojects/spirv-cross-c-shared/meson.build" -Value @"
project('spirv-cross', 'cpp', version: '0.59.0')
cmake = import('cmake')
opts = cmake.subproject_options()
opts.add_cmake_defines({
    'CMAKE_MSVC_RUNTIME_LIBRARY': 'MultiThreaded',
    'CMAKE_POLICY_DEFAULT_CMP0091': 'NEW',
    'SPIRV_CROSS_EXCEPTIONS_TO_ASSERTIONS': 'ON',
    'SPIRV_CROSS_CLI': 'OFF',
    'SPIRV_CROSS_ENABLE_TESTS': 'OFF',
    'SPIRV_CROSS_ENABLE_MSL': 'OFF',
    'SPIRV_CROSS_ENABLE_CPP': 'OFF',
    'SPIRV_CROSS_ENABLE_REFLECT': 'OFF',
    'SPIRV_CROSS_ENABLE_UTIL': 'OFF',
})
spirv_cross_proj = cmake.subproject('spirv-cross', options: opts)
spirv_cross_c_dep = declare_dependency(dependencies: [
    spirv_cross_proj.dependency('spirv-cross-c'),
    spirv_cross_proj.dependency('spirv-cross-core'),
    spirv_cross_proj.dependency('spirv-cross-glsl'),
    spirv_cross_proj.dependency('spirv-cross-hlsl'),
])
meson.override_dependency('spirv-cross-c-shared', spirv_cross_c_dep)
"@
}


# -------- Vulkan Loader --------

function Initialize-VulkanLoader {
    # Manually wrap Vulkan-Loader for UPDATE_DEPS option
    if (-not (Test-Path "$subprojects/vulkan")) {
        New-Item -Path "$subprojects/vulkan" -ItemType Directory | Out-Null
    }
    Set-Content -Path "$subprojects/vulkan/meson.build" -Value @"
project('vulkan', 'cpp', version: '1.3.285')
cmake = import('cmake')
opts = cmake.subproject_options()
opts.add_cmake_defines({
    'UPDATE_DEPS': 'ON',
    'USE_GAS': 'ON',
})
opts.append_link_args(['-lcfgmgr32', '-Wl,/def:../subprojects/vulkan-loader/loader/vulkan-1.def'], target: 'vulkan')
vulkan_proj = cmake.subproject('vulkan-loader', options: opts)
vulkan_dep = vulkan_proj.dependency('vulkan')
meson.override_dependency('vulkan', vulkan_dep)
"@
}


# -------- libjxl --------

function Initialize-Libjxl {
    # Manually wrap libjxl for CMAKE_MSVC_RUNTIME_LIBRARY option
    if (-not (Test-Path "$subprojects/libjxl")) {
        New-Item -Path "$subprojects/libjxl" -ItemType Directory | Out-Null
    }
    Set-Content -Path "$subprojects/libjxl/meson.build" -Value @"
project('libjxl', 'cpp', version: '0.12.0')
cmake = import('cmake')
opts = cmake.subproject_options()
opts.add_cmake_defines({
    'CMAKE_MSVC_RUNTIME_LIBRARY': 'MultiThreaded',
    'BUILD_SHARED_LIBS': 'OFF',
    'BUILD_TESTING': 'OFF',
})
libjxl_proj = cmake.subproject('libjxl-cmake', options: opts)
libjxl_dep = declare_dependency(dependencies: [
    libjxl_proj.dependency('jxl'),
    libjxl_proj.dependency('jxl_base'),
    libjxl_proj.dependency('jxl_cms'),
    libjxl_proj.dependency('hwy'),
    libjxl_proj.dependency('brotlicommon'),
    libjxl_proj.dependency('brotlidec'),
    libjxl_proj.dependency('brotlienc'),
])
meson.override_dependency('libjxl', libjxl_dep)
libjxl_threads_dep = libjxl_proj.dependency('jxl_threads')
meson.override_dependency('libjxl_threads', libjxl_threads_dep)
"@
}


# -------- aom --------

function Initialize-Aom {
    if (-not (Test-Path "$subprojects/aom")) {
        New-Item -Path "$subprojects/aom" -ItemType Directory | Out-Null
    }
    Set-Content -Path "$subprojects/aom/meson.build" -Value @"
project('aom', 'cpp', version: '3.13.1')
cmake = import('cmake')
opts = cmake.subproject_options()
opts.add_cmake_defines({
    'CMAKE_MSVC_RUNTIME_LIBRARY': 'MultiThreaded',
    'BUILD_SHARED_LIBS': 'OFF',
    'BUILD_TESTING': 'OFF',
})
aom_proj = cmake.subproject('aom-cmake', options: opts)
aom_dep = aom_proj.dependency('aom')
meson.override_dependency('aom', aom_dep)
"@
}


# -------- subrandr --------

function Initialize-Subrandr {
    if (-not (Test-Path "$subprojects/subrandr")) {
        git clone https://github.com/afishhh/subrandr --depth 1 $subprojects/subrandr
        Set-Content -Path "$subprojects/subrandr/meson.build" -Value @"
project('subrandr', 'c', version: '1.1.0')
cargo = find_program('cargo', required: true)
cc = meson.get_compiler('c')
subrandr_build = custom_target(
  'subrandr-build',
  output: 'subrandr.stamp',
  command: [
    cargo,
    '-Z', 'unstable-options',
    '-C', '@CURRENT_SOURCE_DIR@',
    'xtask', 'install',
    '--prefix=' + meson.current_build_dir(),
    '--static-library', 'true',
    '--shared-library', 'false'
  ],
  console: true
)
python = find_program('python3')
subrandr_lib = custom_target(
  'subrandr-copy',
  input: subrandr_build,
  output: 'subrandr.lib',
  command: [
    python,
    '-c',
    'import shutil; import sys; shutil.copy2(sys.argv[1], sys.argv[2])',
    meson.current_build_dir() / 'lib' / 'subrandr.lib', '@OUTPUT@'
  ]
)
harfbuzz = dependency('harfbuzz', default_options: ['freetype=enabled'])
dep = declare_dependency(
  sources: subrandr_build,
  link_with: subrandr_lib,
  dependencies: [
    harfbuzz,
    # those deps are hardcoded, because parsing rustc native-static-libs, would
    # be lots of code for little benefit, those libs won't really change.
    cc.find_library('dbghelp', required: true),
    cc.find_library('kernel32', required: true),
    cc.find_library('ntdll', required: true),
    cc.find_library('userenv', required: true),
    cc.find_library('ws2_32', required: true)
  ],
  compile_args: ['-I' + meson.current_build_dir() / 'include'],
)
meson.override_dependency('subrandr', dep)
"@
    }
}


# -------- Wrap-git files --------

function Initialize-WrapGitFiles {
    $projects = @(
        #@{
        #    Path = "$subprojects/ffmpeg.wrap"
        #    URL = "https://gitlab.freedesktop.org/gstreamer/meson-ports/ffmpeg.git"
        #    Revision = "meson-8.1"
        #    Provides = @(
        #        "dependency_names = libavcodec, libavdevice, libavfilter, libavformat, libavutil, libswresample, libswscale"
        #        "program_names = ffmpeg"
        #    )
        #},
        @{
            Path = "$subprojects/libass.wrap"
            URL = "https://github.com/libass/libass"
            Revision = "master"
        },
        @{
            Path = "$subprojects/libplacebo.wrap"
            URL = "https://code.videolan.org/videolan/libplacebo.git"
            Revision = "master"
        },
        @{
            Path = "$subprojects/dav1d.wrap"
            URL = "https://code.videolan.org/videolan/dav1d"
            Revision = "master"
            Provides = @(
                "dav1d = dav1d_dep"
            )
        },
        @{
            Path = "$subprojects/spirv-cross.wrap"
            URL = "https://github.com/KhronosGroup/SPIRV-Cross"
            Revision = "main"
            Method = "cmake"
        },
        @{
            Path = "$subprojects/vulkan-loader.wrap"
            URL = "https://github.com/KhronosGroup/Vulkan-Loader"
            Revision = "main"
            Method = "cmake"
        },
        @{
            Path = "$subprojects/libjxl-cmake.wrap"
            URL = "https://github.com/libjxl/libjxl"
            Revision = "main"
        },
        @{
            Path = "$subprojects/aom-cmake.wrap"
            URL = "https://aomedia.googlesource.com/aom"
            Revision = "main"
        }
    )

    foreach ($project in $projects) {
        $content = @"
[wrap-git]
url = $($project.URL)
revision = $($project.Revision)
depth = 1
clone-recursive = true
"@
        if ($project.ContainsKey('Method')) {
            $content += "`nmethod = $($project.Method)"
        }
        if ($project.ContainsKey('Provides')) {
            $provide = "[provide]`n$($project.Provides -join "`n")"
            $content += "`n$provide"
        }
        Set-Content -Path $project.Path -Value $content
    }
}


# -------- ffmpeg (pre-built) --------

function Initialize-Ffmpeg {
    $ffmpegSrc   = "E:/3party/ffmpeg"
    $ffmpegBuild = "E:/3party/ffmpeg/build-cmake"

    if (-not (Test-Path "$subprojects/ffmpeg")) {
        New-Item -Path "$subprojects/ffmpeg" -ItemType Directory | Out-Null
    }
    Set-Content -Path "$subprojects/ffmpeg/meson.build" -Value @"
project('ffmpeg', 'c', version: '7.1')

cc = meson.get_compiler('c')
_inc   = include_directories('$ffmpegSrc')
_build = '$ffmpegBuild'

_avutil     = cc.find_library('avutil',     dirs: [_build / 'libavutil'],     required: true)
_swresample = cc.find_library('swresample', dirs: [_build / 'libswresample'], required: true)
_swscale    = cc.find_library('swscale',    dirs: [_build / 'libswscale'],    required: true)
_avcodec    = cc.find_library('avcodec',    dirs: [_build / 'libavcodec'],    required: true)
_avformat   = cc.find_library('avformat',   dirs: [_build / 'libavformat'],   required: true)
_avfilter   = cc.find_library('avfilter',   dirs: [_build / 'libavfilter'],   required: true)
_avdevice   = cc.find_library('avdevice',   dirs: [_build / 'libavdevice'],   required: true)

meson.override_dependency('libavutil',     declare_dependency(dependencies: _avutil,     include_directories: _inc))
meson.override_dependency('libswresample', declare_dependency(dependencies: _swresample, include_directories: _inc))
meson.override_dependency('libswscale',    declare_dependency(dependencies: _swscale,    include_directories: _inc))
meson.override_dependency('libavcodec',    declare_dependency(dependencies: _avcodec,    include_directories: _inc))
meson.override_dependency('libavformat',   declare_dependency(dependencies: _avformat,   include_directories: _inc))
meson.override_dependency('libavfilter',   declare_dependency(dependencies: _avfilter,   include_directories: _inc))
meson.override_dependency('libavdevice',   declare_dependency(dependencies: _avdevice,   include_directories: _inc))
"@
}


# -------- Configure --------

function Invoke-MesonSetup {
    param([string]$AmfExtractPath)

    meson setup build `
        --wrap-mode=forcefallback `
        -Ddefault_library=static `
        -Dc_args="-I$AmfExtractPath" `
        -Dlibmpv=false `
        -Dtests=true `
        -Dgpl=true `
        -Dharfbuzz:freetype=enabled `
        -Dlcms2:fastfloat=true `
        -Dlcms2:jpeg=disabled `
        -Dlcms2:tiff=disabled `
        -Dlibass:test=enabled `
        -Dlibjpeg-turbo:tests=disabled `
        -Dlibusb:tests=false `
        -Dlibusb:examples=false `
        -Dlibplacebo:demos=false `
        -Dlibplacebo:lcms=enabled `
        -Dlibplacebo:shaderc=enabled `
        -Dlibplacebo:tests=false `
        -Dlibplacebo:vulkan=enabled `
        -Dlibplacebo:d3d11=enabled `
    -Dlibpsl:tests=false `
        -Dxxhash:inline-all=true `
        -Dxxhash:cli=false `
        -Dluajit:amalgam=true `
        -Damf=enabled `
        -Dd3d11=enabled `
        -Dsubrandr=enabled `
        -Dvulkan=enabled `
        -Djavascript=enabled `
        -Dwin32-smtc=enabled `
        -Dlua=luajit `
        -Ddrm=disabled `
        -Dlibarchive=disabled `
        -Drubberband=disabled `
        -Dwayland=disabled `
        -Dx11=disabled `
        -Dc_launcher=sccache `
        -Dcpp_launcher=sccache
}


# -------- Build --------

function Invoke-NinjaBuild {
    ninja -C build mpv.exe mpv.com
    cp ./build/subprojects/vulkan-loader/vulkan.dll ./build/vulkan-1.dll
    cp ./etc/mpv-*.bat ./build
    ./build/mpv.com -v --no-config
}


# --- main ---

$subprojects = "subprojects"
if (-not (Test-Path $subprojects)) {
    New-Item -Path $subprojects -ItemType Directory | Out-Null
}

$amfExtractPath = Initialize-AmfHeaders
Initialize-Shaderc
Initialize-SpirvCross
Initialize-VulkanLoader
Initialize-Libjxl
Initialize-Aom
Initialize-Subrandr
Initialize-WrapGitFiles
Initialize-Ffmpeg
Invoke-MesonSetup -AmfExtractPath $amfExtractPath

if ($Build) {
    Invoke-NinjaBuild
}