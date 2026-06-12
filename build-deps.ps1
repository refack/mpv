<#
.SYNOPSIS
    Builds shaderc and SPIRV-Cross to sysroot\, for fast non-recursive meson setup.
    Run once, or after updating dep sources in subprojects\.

.PARAMETER Sysroot
    Installation prefix. Defaults to .\sysroot.

.PARAMETER ForceReconfigure
    Delete existing cmake build dirs and reconfigure from scratch.
#>
param(
    [string]$Sysroot = (Join-Path $PSScriptRoot 'sysroot'),
    [switch]$ForceReconfigure
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Set-StrictMode -Version Latest

$subprojects = Join-Path $PSScriptRoot 'subprojects'
$buildDeps   = Join-Path $PSScriptRoot 'build-deps'

$commonArgs = @(
    '-G', 'Ninja',
    '-DCMAKE_C_COMPILER=clang-cl',
    '-DCMAKE_CXX_COMPILER=clang-cl',
    '-DCMAKE_BUILD_TYPE=Release',
    '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded',
    '-DCMAKE_POLICY_DEFAULT_CMP0091=NEW',
    "-DCMAKE_INSTALL_PREFIX=$Sysroot"
)

New-Item -ItemType Directory -Force -Path $Sysroot  | Out-Null
New-Item -ItemType Directory -Force -Path $buildDeps | Out-Null


# ---------- shaderc ----------

function Build-Shaderc {
    $src = Join-Path $subprojects 'shaderc_cmake'
    $bld = Join-Path $buildDeps   'shaderc'

    if (-not (Test-Path $src)) {
        Write-Error "shaderc source not found at $src — run joles-build1.ps1 -ConfigureOnly first to clone it."
    }

    # git-sync-deps populates third_party/{glslang,spirv-tools,spirv-headers}
    if (-not (Test-Path (Join-Path $src 'third_party\glslang'))) {
        Write-Host 'shaderc: running git-sync-deps ...'
        $py = (Get-Command python3 -ErrorAction SilentlyContinue)?.Source `
           ?? (Get-Command python -ErrorAction Stop).Source
        & $py (Join-Path $src 'utils\git-sync-deps')
    }

    if ($ForceReconfigure -and (Test-Path $bld)) {
        Remove-Item -Recurse -Force $bld
    }

    if (-not (Test-Path $bld)) {
        Write-Host 'shaderc: configuring ...'
        cmake -B $bld -S $src @commonArgs `
            -DSHADERC_SKIP_INSTALL=OFF `
            -DSHADERC_SKIP_TESTS=ON `
            -DSHADERC_SKIP_EXAMPLES=ON `
            -DSHADERC_SKIP_COPYRIGHT_CHECK=ON
    }

    Write-Host 'shaderc: building ...'
    cmake --build $bld --config Release
    Write-Host 'shaderc: installing ...'
    cmake --install $bld --config Release

    # Write a pkg-config file that uses shaderc_combined (all deps in one archive).
    # cmake's own shaderc.pc (if generated) links shaderc separately and requires
    # glslang/spirv-tools on the link line, which is harder to express portably.
    $pkgDir = Join-Path $Sysroot 'lib\pkgconfig'
    New-Item -ItemType Directory -Force -Path $pkgDir | Out-Null
    $prefix = $Sysroot.Replace('\', '/')
    Set-Content -Path (Join-Path $pkgDir 'shaderc.pc') -Value @"
prefix=$prefix
libdir=`${prefix}/lib
includedir=`${prefix}/include

Name: shaderc
Description: shaderc GLSL/HLSL to SPIR-V compiler (static combined)
Version: 2024.1
Libs: -L`${libdir} -lshaderc_combined
Cflags: -I`${includedir}
"@
    Write-Host 'shaderc: done.'
}


# ---------- SPIRV-Cross ----------

function Build-SpirvCross {
    $src = Join-Path $subprojects 'spirv-cross'
    $bld = Join-Path $buildDeps   'spirv-cross'

    if (-not (Test-Path $src)) {
        Write-Error "SPIRV-Cross source not found at $src — run joles-build1.ps1 -ConfigureOnly first to clone it."
    }

    if ($ForceReconfigure -and (Test-Path $bld)) {
        Remove-Item -Recurse -Force $bld
    }

    if (-not (Test-Path $bld)) {
        Write-Host 'SPIRV-Cross: configuring ...'
        cmake -B $bld -S $src @commonArgs `
            -DSPIRV_CROSS_EXCEPTIONS_TO_ASSERTIONS=ON `
            -DSPIRV_CROSS_CLI=OFF `
            -DSPIRV_CROSS_ENABLE_TESTS=OFF `
            -DSPIRV_CROSS_ENABLE_MSL=OFF `
            -DSPIRV_CROSS_ENABLE_CPP=OFF `
            -DSPIRV_CROSS_ENABLE_REFLECT=OFF `
            -DSPIRV_CROSS_ENABLE_UTIL=OFF
    }

    Write-Host 'SPIRV-Cross: building ...'
    cmake --build $bld --config Release
    Write-Host 'SPIRV-Cross: installing ...'
    cmake --install $bld --config Release

    # The cmake package installs as 'spirv_cross_c'; meson looks for 'spirv-cross-c-shared'.
    # A pkg-config file bridges the naming gap.
    $pkgDir = Join-Path $Sysroot 'lib\pkgconfig'
    New-Item -ItemType Directory -Force -Path $pkgDir | Out-Null
    $prefix = $Sysroot.Replace('\', '/')
    Set-Content -Path (Join-Path $pkgDir 'spirv-cross-c-shared.pc') -Value @"
prefix=$prefix
libdir=`${prefix}/lib
includedir=`${prefix}/include

Name: spirv-cross-c-shared
Description: SPIRV-Cross C API (static)
Version: 0.59.0
Libs: -L`${libdir} -lspirv-cross-c -lspirv-cross-core -lspirv-cross-glsl -lspirv-cross-hlsl
Cflags: -I`${includedir}
"@
    Write-Host 'SPIRV-Cross: done.'
}


# ---------- main ----------

Build-Shaderc
Build-SpirvCross

Write-Host ''
Write-Host "Sysroot ready at: $Sysroot"
Write-Host 'Next: meson setup buildDir --native-file msvc-clang.ini'