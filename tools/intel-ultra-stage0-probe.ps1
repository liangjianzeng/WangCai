param(
    [string]$WangCaiRoot = 'E:\DTXY\WangCai',
    [string]$OutputPath = 'E:\DTXY\TongYi-Lite\docs\IntelUltra_WangCaiBase_Stage0_环境与后端清单_20261226.json',
    [string]$ModelRoot = 'E:\DTXY'
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$backendBin = Join-Path $WangCaiRoot 'src\llama\build\bin'
$server = Join-Path $backendBin 'llama-server.exe'
$ovlibs = Join-Path $backendBin 'ovlibs'
$vulkanDll = Join-Path $backendBin 'ggml-vulkan.dll'
$openvinoDll = Join-Path $backendBin 'ggml-openvino.dll'

if (-not (Test-Path $server)) { throw "llama-server.exe not found: $server" }
if (-not (Test-Path $ovlibs)) { throw "ovlibs not found: $ovlibs" }

$env:PATH = $ovlibs + ';' + $env:PATH

function Invoke-NativeCapture {
    param([string]$FileName, [string]$Arguments)
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $FileName
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $WangCaiRoot
    $psi.EnvironmentVariables['PATH'] = $env:PATH
    $p = [System.Diagnostics.Process]::new()
    $p.StartInfo = $psi
    [void]$p.Start()
    $stdout = $p.StandardOutput.ReadToEnd()
    $stderr = $p.StandardError.ReadToEnd()
    [void]$p.WaitForExit()
    $exitCode = $p.ExitCode
    [void]$p.Dispose()
    return [pscustomobject]@{ ExitCode = $exitCode; Stdout = $stdout; Stderr = $stderr }
}

$device = Invoke-NativeCapture -FileName $server -Arguments '--list-devices'
$version = Invoke-NativeCapture -FileName $server -Arguments '--version'
$deviceOutput = $device.Stdout
if ($device.Stderr) { $deviceOutput += "`r`n$($device.Stderr)" }
$versionOutput = $version.Stdout
if ($version.Stderr) { $versionOutput += "`r`n$($version.Stderr)" }
$deviceExitCode = $device.ExitCode
$versionExitCode = $version.ExitCode

$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$video = Get-CimInstance Win32_VideoController
$accelerators = Get-PnpDevice -Class 'ComputeAccelerator'
$computer = Get-CimInstance Win32_ComputerSystem

$targetModelName = 'Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS'
$modelFiles = Get-ChildItem -Path $ModelRoot -Recurse -File -Include '*.gguf' `
    -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like "$targetModelName*.gguf" } |
    ForEach-Object {
        [pscustomobject]@{
            FullName = $_.FullName
            Length = $_.Length
            Sha256 = (Get-FileHash -Path $_.FullName -Algorithm SHA256).Hash
        }
    }

$inventory = [ordered]@{
    capturedAt = (Get-Date).ToString('o')
    host = [ordered]@{
        cpu = $cpu.Name
        cores = $cpu.NumberOfCores
        logicalProcessors = $cpu.NumberOfLogicalProcessors
        manufacturer = $computer.Manufacturer
        model = $computer.Model
        totalPhysicalMemoryBytes = $computer.TotalPhysicalMemory
        videoControllers = @($video | ForEach-Object { $_.Name })
        computeAccelerators = @($accelerators | ForEach-Object { $_.FriendlyName })
    }
    wangCai = [ordered]@{
        server = $server
        openvinoLibs = $ovlibs
        backendArtifacts = [ordered]@{
            vulkanDll = $vulkanDll
            vulkanDllPresent = (Test-Path $vulkanDll)
            openvinoDll = $openvinoDll
            openvinoDllPresent = (Test-Path $openvinoDll)
        }
        versionOutput = $versionOutput.Trim()
        versionStdout = $version.Stdout.Trim()
        versionStderr = $version.Stderr.Trim()
        versionExitCode = $versionExitCode
        deviceOutput = $deviceOutput.Trim()
        deviceStdout = $device.Stdout.Trim()
        deviceStderr = $device.Stderr.Trim()
        deviceExitCode = $deviceExitCode
    }
    targetModel = [ordered]@{
        name = $targetModelName
        filter = "$targetModelName*.gguf"
        root = $ModelRoot
        files = @($modelFiles)
        found = ($modelFiles.Count -gt 0)
    }
}

$inventory | ConvertTo-Json -Depth 5 | Set-Content -Path $OutputPath -Encoding utf8
$inventory | ConvertTo-Json -Depth 5
