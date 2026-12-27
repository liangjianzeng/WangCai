<#
    configure.ps1 - CMake-configure the vendored llama.cpp with the OpenVINO backend only.

    Runs inside a Visual Studio developer environment. The commands are written into a .bat file
    and executed by cmd.exe: calling vcvars64.bat inline from PowerShell
    (cmd /c "call vcvars64.bat && cmake ...") loses the && chain through quoting and produces a
    misleading "No CMAKE_C_COMPILER could be found".
#>
param(
    [Parameter(Mandatory = $true)][string]$OpenVinoDir,
    [string]$LlamaDir = '',
    [string]$BuildType = 'Release',
    [string]$Ninja = 'ninja',
    [switch]$RelWithDebInfo
)

$ErrorActionPreference = 'Stop'
# Keep cmake's own diagnostics: under EAP=Stop, PowerShell 7.3+ turns a non-zero native exit into a
# terminating error before the $LASTEXITCODE check below can report it.
if (Test-Path 'Variable:PSNativeCommandUseErrorActionPreference') {
    $PSNativeCommandUseErrorActionPreference = $false
}
$repo = Split-Path -Parent $PSScriptRoot
if (-not $LlamaDir) { $LlamaDir = Join-Path (Join-Path $repo 'src') 'llama' }
if ($RelWithDebInfo) { $BuildType = 'RelWithDebInfo' }
$build = Join-Path $LlamaDir 'build'
$OpenVinoDir = (Resolve-Path $OpenVinoDir).Path
$onWindows = ($env:OS -eq 'Windows_NT')

if (-not (Test-Path (Join-Path $OpenVinoDir 'OpenVINOConfig.cmake'))) {
    throw "no OpenVINOConfig.cmake in $OpenVinoDir - point -OpenVinoDir at the cmake/ dir of an OpenVINO package or unpacked wheel"
}

# Windows needs a Visual Studio developer environment; locate vcvars64.bat through vswhere so a
# non-default VS install/layout still works. Linux/macOS use the native toolchain directly.
$prologue = ''
if ($onWindows) {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path $vswhere)) { throw "vswhere.exe not found - install VS 2022 Build Tools with the C++ workload" }
    $vsPath = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
            -property installationPath | Select-Object -First 1)
    if (-not $vsPath) { throw "no Visual Studio installation with the C++ toolset was found" }
    $vcvars = Join-Path (Join-Path (Join-Path $vsPath 'VC') 'Auxiliary') 'Build\vcvars64.bat'
    if (-not (Test-Path $vcvars)) { throw "vcvars64.bat missing from $vsPath" }
    $prologue = "call `"$vcvars`" >nul || exit /b 1"
}

$tmp = Join-Path $repo 'tmp'
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

# Allow pointing at a ninja that is not on PATH (e.g. the one bundled with the Android SDK).
$ninjaDir = ''
$ninjaFull = Get-Command $Ninja -ErrorAction SilentlyContinue
if ($ninjaFull) { $ninjaDir = Split-Path $ninjaFull.Source -Parent }
if (-not $ninjaDir -and (Test-Path $Ninja)) { $ninjaDir = Split-Path $Ninja -Parent }

$cmakeArgs = @(
    '-DCMAKE_BUILD_TYPE=' + $BuildType,
    '-DGGML_OPENVINO=ON',
    '-DGGML_CUDA=OFF', '-DGGML_VULKAN=OFF', '-DGGML_SYCL=OFF', '-DGGML_OPENCL=OFF', '-DGGML_RPC=OFF',
    '-DGGML_CCACHE=OFF', '-DLLAMA_CURL=OFF',
    '-DOpenVINO_DIR="' + $OpenVinoDir + '"'
)

# CMake 4 removed compatibility with cmake_minimum_required(<3.5). llama.cpp's vendored projects and
# the packaged OpenVINO config files still declare older minimums, so with CMake 4 the configure dies
# with a message about removed compatibility rather than anything about this project. Pinning the
# policy floor keeps it usable; installing cmake<4 is the other option (what CI does).
$cmakeLine = (& cmake --version 2>$null | Select-Object -First 1)
Write-Host ("cmake: " + $cmakeLine)
if ("$cmakeLine" -match '\b([4-9])\.\d+') {
    Write-Host 'cmake >= 4 detected - passing CMAKE_POLICY_VERSION_MINIMUM=3.5'
    $cmakeArgs += '-DCMAKE_POLICY_VERSION_MINIMUM=3.5'
}
$cmakeArgs = $cmakeArgs -join ' '

Write-Output "configuring $LlamaDir (OpenVINO=$OpenVinoDir, build=$BuildType)"
if ($onWindows) {
    $pathPre = if ($ninjaDir) { "set `"PATH=$ninjaDir;%PATH%`"" } else { '' }
    $bat = Join-Path $tmp 'configure.bat'
    @(
        '@echo off'
        $prologue
        $pathPre
        "cmake -S `"$LlamaDir`" -B `"$build`" -G Ninja $cmakeArgs || exit /b 1"
        'echo EXITCODE=0'
    ) | Where-Object { $_ -ne '' } | Set-Content -Path $bat -Encoding ASCII
    # Redirect inside cmd, not through PowerShell: under PS 5.1 + EAP=Stop the first stderr line from
    # cmake becomes a terminating NativeCommandError before the exit-code check runs (2026-12-27 target
    # incident). Same idiom as build.ps1 L54-56; the log file also keeps full cmake text unparsed.
    cmd.exe /c "`"$bat`" > `"$(Join-Path $tmp 'configure.log')`" 2>&1"
}
else {
    $sh = Join-Path $tmp 'configure.sh'
    # Single-quoted on purpose. In a double-quoted PowerShell string, $PATH is expanded by PowerShell -
    # which has no such variable - so the generated script would read: export PATH="/path/to/ninja:"
    # That erases PATH, and cmake then reports "No CMAKE_C_COMPILER could be found" on a runner that
    # obviously has gcc. The Windows branch above gets away with %PATH% because that is not PS syntax.
    $exports = if ($ninjaDir) { 'export PATH="' + $ninjaDir + ':$PATH"' } else { '' }
    @(
        '#!/usr/bin/env bash'
        'set -e'
        $exports
        "cmake -S `"$LlamaDir`" -B `"$build`" -G Ninja $cmakeArgs"
        'echo EXITCODE=0'
    ) | Where-Object { $_ -ne '' } | Set-Content -Path $sh
    bash $sh
}
if ($LASTEXITCODE -ne 0) { throw "cmake configure failed (exit $LASTEXITCODE)" }
Write-Output 'next: tools/build.ps1'
