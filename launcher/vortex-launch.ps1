# VORTEX Hardware-Adaptive Runtime Launcher (GPL-3.0-or-later)
# Generic Xbox Series (D3D12.X) runtime runner for Windows 10/11.
# Automatically profiles GPU vendor/architecture, VRAM, system RAM, and CPU threads.
[CmdletBinding()]
param(
    [string]$TitleExe = '',
    [ValidateSet('Auto', 'AMD-RDNA2', 'AMD-RDNA34', 'NVIDIA-RTX', 'Intel-Arc', 'Safe-8GB')]
    [string]$Profile = 'Auto',
    [string]$Theme = 'crimson',
    [ValidateSet('series-x', 'series-s')]
    [string]$Console = 'series-x',
    [string]$Resolution = '',
    [string]$UpscalerScale = '',
    [string]$FrameRate = '60',
    [string]$FrameGen = 'ini',
    [ValidateSet('borderless', 'windowed')]
    [string]$DisplayMode = 'borderless',
    [ValidateSet('off', 'mini', 'medium')]
    [string]$Overlay = 'mini',
    [string]$StreamBudget = 'auto',
    [switch]$AllowTearing,
    [switch]$NoEvenPacing,
    [switch]$NoGpuUploadPool,
    [switch]$NoPreserveDcc,
    [switch]$ForceStereo,
    [string]$ExtraArgs = '',
    [switch]$DryRun,
    [switch]$PrintHardwareJson,
    [string]$SimGpuName = '',
    [int]$SimVramGb = 0,
    [int]$SimRamGb = 0,
    [int]$SimThreads = 0
)

$ErrorActionPreference = 'Stop'

function Get-VortexVramBytesFromRegistry {
    param([string]$AdapterName)
    $best = [uint64]0
    try {
        $base = 'HKLM:\SYSTEM\ControlSet001\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
        if (Test-Path -LiteralPath $base) {
            foreach ($sub in Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue) {
                if ($sub.PSChildName -notmatch '^[0-9]{4}$') { continue }
                $props = Get-ItemProperty -LiteralPath $sub.PSPath -ErrorAction SilentlyContinue
                if ($null -eq $props) { continue }
                $desc = ''
                if ($props.PSObject.Properties['DriverDesc']) { $desc = [string]$props.DriverDesc }
                if (-not $desc -and $props.PSObject.Properties['HardwareInformation.AdapterString']) {
                    $raw = $props.'HardwareInformation.AdapterString'
                    if ($raw -is [byte[]]) {
                        $desc = [System.Text.Encoding]::Unicode.GetString($raw).Trim([char]0)
                    } else {
                        $desc = [string]$raw
                    }
                }
                if ($AdapterName -and $desc -and ($desc.IndexOf($AdapterName, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) -and ($AdapterName.IndexOf($desc, [System.StringComparison]::OrdinalIgnoreCase) -lt 0)) {
                    continue
                }
                if ($props.PSObject.Properties['HardwareInformation.qwMemorySize']) {
                    $v = $props.'HardwareInformation.qwMemorySize'
                    $bytes = [uint64]0
                    if ($v -is [byte[]] -and $v.Length -ge 8) {
                        $bytes = [System.BitConverter]::ToUInt64($v, 0)
                    } else {
                        try { $bytes = [uint64]$v } catch { $bytes = [uint64]0 }
                    }
                    if ($bytes -gt $best) { $best = $bytes }
                }
            }
        }
    } catch { }
    return $best
}

function Get-VortexHardwareInfo {
    param(
        [string]$OverrideGpu = '',
        [int]$OverrideVramGb = 0,
        [int]$OverrideRamGb = 0,
        [int]$OverrideThreads = 0
    )

    $gpuName = 'Unknown GPU'
    $vramGb = 8
    $monitorW = 1920
    $monitorH = 1080
    $monitorHz = 60

    if ($OverrideGpu) {
        $gpuName = $OverrideGpu
        $vramGb = if ($OverrideVramGb -gt 0) { $OverrideVramGb } else { 12 }
    } else {
        try {
            $gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue | Where-Object {
                $_.Name -and $_.Name -notmatch 'Microsoft Basic|Remote Desktop|Parsec|Virtual|Meta|Oculus|Citrix|DameWare'
            })
            # Prefer discrete AMD/NVIDIA/Intel Arc over integrated graphics
            $picked = $gpus | Where-Object { $_.Name -match 'NVIDIA|GeForce|RTX|GTX|Radeon RX|Radeon PRO|Arc' } | Select-Object -First 1
            if ($null -eq $picked) { $picked = $gpus | Select-Object -First 1 }
            if ($null -ne $picked) {
                $gpuName = [string]$picked.Name
                $regBytes = Get-VortexVramBytesFromRegistry -AdapterName $gpuName
                if ($regBytes -gt [uint64](512MB)) {
                    $vramGb = [int][Math]::Round($regBytes / 1GB)
                } elseif ($picked.AdapterRAM -and [uint64]$picked.AdapterRAM -gt 0) {
                    $vramGb = [int][Math]::Max(4, [Math]::Round([uint64]$picked.AdapterRAM / 1GB))
                }
                if ($picked.CurrentHorizontalResolution -and $picked.CurrentVerticalResolution) {
                    $monitorW = [int]$picked.CurrentHorizontalResolution
                    $monitorH = [int]$picked.CurrentVerticalResolution
                }
                if ($picked.CurrentRefreshRate -and [int]$picked.CurrentRefreshRate -ge 30) {
                    $monitorHz = [int]$picked.CurrentRefreshRate
                }
            }
        } catch { }
        if ($OverrideVramGb -gt 0) { $vramGb = $OverrideVramGb }
    }

    $cpuName = 'Unknown CPU'
    $cores = 6
    $threads = [Environment]::ProcessorCount
    try {
        $cpu = Get-CimInstance -ClassName Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $cpu) {
            $cpuName = ([string]$cpu.Name).Trim()
            if ($cpu.NumberOfCores) { $cores = [int]$cpu.NumberOfCores }
            if ($cpu.NumberOfLogicalProcessors) { $threads = [int]$cpu.NumberOfLogicalProcessors }
        }
    } catch { }
    if ($OverrideThreads -gt 0) {
        $threads = $OverrideThreads
        $cores = [int][Math]::Max(2, [Math]::Floor($threads / 2))
    }

    $ramGb = 16
    if ($OverrideRamGb -gt 0) {
        $ramGb = $OverrideRamGb
    } else {
        try {
            $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($null -ne $cs -and $cs.TotalPhysicalMemory) {
                $ramGb = [int][Math]::Round([double]$cs.TotalPhysicalMemory / 1GB)
            }
        } catch { }
    }

    $vendor = 'Generic'
    $arch = 'Generic'
    $detectedProfile = 'Safe-8GB'

    if ($gpuName -match 'NVIDIA|GeForce|RTX|GTX|Quadro|TITAN') {
        $vendor = 'NVIDIA'
        $arch = if ($gpuName -match 'RTX') { 'RTX' } else { 'GTX' }
        $detectedProfile = if ($vramGb -le 8) { 'Safe-8GB' } else { 'NVIDIA-RTX' }
    } elseif ($gpuName -match 'AMD|Radeon') {
        $vendor = 'AMD'
        if ($gpuName -match 'RX\s*(7[0-9]{3}|8[0-9]{3}|9[0-9]{3})|RDNA\s*[34]') {
            $arch = 'RDNA3/4'
            $detectedProfile = if ($vramGb -le 8) { 'Safe-8GB' } else { 'AMD-RDNA34' }
        } elseif ($gpuName -match 'RX\s*6[0-9]{3}|W6[0-9]{3}|RDNA\s*2') {
            $arch = 'RDNA2'
            $detectedProfile = if ($vramGb -le 8) { 'Safe-8GB' } else { 'AMD-RDNA2' }
        } else {
            $arch = 'Radeon'
            $detectedProfile = if ($vramGb -le 8) { 'Safe-8GB' } else { 'AMD-RDNA2' }
        }
    } elseif ($gpuName -match 'Intel|Arc') {
        $vendor = 'Intel'
        $arch = if ($gpuName -match 'Arc') { 'Arc' } else { 'iGPU' }
        $detectedProfile = if ($vramGb -le 8) { 'Safe-8GB' } else { 'Intel-Arc' }
    } else {
        $detectedProfile = 'Safe-8GB'
    }

    return [PSCustomObject]@{
        GpuName         = $gpuName
        Vendor          = $vendor
        Arch            = $arch
        VramGb          = $vramGb
        CpuName         = $cpuName
        Cores           = $cores
        Threads         = $threads
        RamGb           = $ramGb
        MonitorWidth    = $monitorW
        MonitorHeight   = $monitorH
        MonitorHz       = $monitorHz
        DetectedProfile = $detectedProfile
    }
}

$bin = $PSScriptRoot
$here = Split-Path -Parent $bin
$vortexExe = Join-Path $bin 'vortex.exe'

$hw = Get-VortexHardwareInfo -OverrideGpu $SimGpuName -OverrideVramGb $SimVramGb -OverrideRamGb $SimRamGb -OverrideThreads $SimThreads

if ($PrintHardwareJson) {
    $hw | ConvertTo-Json -Compress
    exit 0
}

$activeProfile = if ($Profile -eq 'Auto') { $hw.DetectedProfile } else { $Profile }

# Validate user options
$resVal = $Resolution.Trim().ToLowerInvariant()
if ($resVal -eq 'native' -or $resVal -eq 'default') { $resVal = '' }
if ($resVal -and $resVal -notmatch '^(3840x2160|2560x1440|1920x1080|1664x936|1280x720)$') {
    throw "Invalid -Resolution '$Resolution': expected 3840x2160, 2560x1440, 1920x1080, 1664x936, 1280x720, or empty."
}
$scaleVal = $UpscalerScale.Trim().ToLowerInvariant()
if ($scaleVal -in 'auto', 'ini', 'default', 'in-game f10') { $scaleVal = '' }
if ($scaleVal -and $scaleVal -notmatch '^(0\.[0-9]+|1(\.0+)?)$') {
    throw "Invalid -UpscalerScale '$UpscalerScale': expected a float between 0.33 and 1.0."
}
$frVal = $FrameRate.Trim().ToLowerInvariant()
if ($frVal -eq 'uncapped') { $frVal = '' }
if ($frVal -and $frVal -notin '30', '40', '60') {
    throw "Invalid -FrameRate '$FrameRate': expected 30, 40, 60, or uncapped."
}
$fgVal = $FrameGen.Trim().ToLowerInvariant()
if ($fgVal -notin 'ini', 'off', 'xess2x', 'xess3x', 'xess4x', 'fsr2x', 'dlss2x', 'mvfg2x', '2x', '3x', '4x') {
    throw "Invalid -FrameGen '$FrameGen': expected ini, off, xess2x, fsr2x, dlss2x, mvfg2x, 2x, 3x, or 4x."
}

# Hardware-adaptive tuning matrix
$effectiveVram = if ($activeProfile -eq 'Safe-8GB') { [Math]::Min($hw.VramGb, 8) } else { $hw.VramGb }
$isAmdProfile = ($activeProfile -eq 'AMD-RDNA2' -or $activeProfile -eq 'AMD-RDNA34') -or ($activeProfile -eq 'Safe-8GB' -and $hw.Vendor -eq 'AMD')

# VRAM-tiered budgets
if ($effectiveVram -le 8) {
    $aliasShare = '1'
    $keptMipsMb = '256'
    $rtPositionsMb = '128'
    $autoStreamBudget = '3000'
} elseif ($effectiveVram -le 12) {
    $aliasShare = '0'
    $keptMipsMb = '512'
    $rtPositionsMb = '192'
    $autoStreamBudget = '4000'
} else {
    $aliasShare = '0'
    $keptMipsMb = '1024'
    $rtPositionsMb = '256'
    $autoStreamBudget = if ($hw.RamGb -le 20) { '5000' } else { 'default' }
}

# RAM-tiered page cache & mip staging pool
if ($hw.RamGb -lt 12) {
    $arenaKeepMb = '64'
    $mipsPoolMb = '48'
} elseif ($hw.RamGb -le 20) {
    $arenaKeepMb = '256'
    $mipsPoolMb = '96'
} else {
    $arenaKeepMb = '512'
    $mipsPoolMb = '128'
}

# CPU-tiered thread balance & subrender workers
$subrenderWorkers = if ($hw.Threads -le 8) { '5' } elseif ($hw.Threads -le 12) { '6' } else { '8' }
$jobPrio = if ($hw.Threads -le 12) { '0' } else { '1' }

$resolvedBudget = $StreamBudget.Trim().ToLowerInvariant()
if (-not $resolvedBudget -or $resolvedBudget -eq 'auto') {
    $resolvedBudget = $autoStreamBudget
}
if ($resolvedBudget -ne 'default' -and $resolvedBudget -notmatch '^[1-9][0-9]{2,5}$') {
    throw "Invalid -StreamBudget '$StreamBudget': expected auto, default, or MB integer (e.g. 3000, 4000, 5000)."
}

# Optional drop-in directories (only wired when user placed SDK DLLs / shaders inside)
$dlssDir = Join-Path $bin 'dlss'
$fsrDir = Join-Path $bin 'fsr'
$xessDir = Join-Path $bin 'xess'
$shaderDir = Join-Path $bin 'shader-replace'
$shaderWideDir = Join-Path $shaderDir 'heap-2097152'

$hasDlss = (Test-Path -LiteralPath $dlssDir) -and (@(Get-ChildItem -LiteralPath $dlssDir -Filter '*.dll' -ErrorAction SilentlyContinue).Count -gt 0)
$hasFsr = (Test-Path -LiteralPath $fsrDir) -and (@(Get-ChildItem -LiteralPath $fsrDir -Filter '*.dll' -ErrorAction SilentlyContinue).Count -gt 0)
$hasXess = (Test-Path -LiteralPath $xessDir) -and (@(Get-ChildItem -LiteralPath $xessDir -Filter '*.dll' -ErrorAction SilentlyContinue).Count -gt 0)
$hasAmdShaders = (Test-Path -LiteralPath $shaderWideDir) -and (@(Get-ChildItem -LiteralPath $shaderWideDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '^\.(dxil|cso|bin)$' }).Count -gt 0)

# Clean environment slate (never inherit stale LARP_* or VORTEX_* vars)
Get-ChildItem env:LARP_* -ErrorAction SilentlyContinue | ForEach-Object { Remove-Item "env:$($_.Name)" }
Get-ChildItem env:VORTEX_* -ErrorAction SilentlyContinue | ForEach-Object { Remove-Item "env:$($_.Name)" }

$cacheDir = Join-Path $here 'cache'
$dataDir = Join-Path $here 'data'
$logsDir = Join-Path $here 'logs'

$env:VORTEX_THEME = $Theme
$env:LARP_OVERLAY_THEME = $Theme
$env:LARP_CACHE_DIR = $cacheDir
$env:LARP_DATA_DIR = $dataDir

if ($hasDlss) { $env:LARP_DLSS_PATH = $dlssDir }
if ($hasFsr)  { $env:LARP_FSR_PATH  = $fsrDir }
if ($hasXess) { $env:LARP_XESS_PATH = $xessDir }

# GPU-vendor specific tuning (strictly isolated: zero AMD flags on NVIDIA/Intel)
$env:LARP_HOST_FLOAT = '1'
if ($isAmdProfile) {
    $env:LARP_FP16_FULL = '2'
    $env:LARP_RT_WHOLE = '1'
    if ($hasAmdShaders) {
        $env:LARP_SHADER_REPLACE = $shaderDir
    }
}

# Memory, streaming & scheduler tuning
$env:LARP_ALIAS_SHARE = $aliasShare
$env:LARP_KEPT_MIPS_MB = $keptMipsMb
$env:LARP_RT_POSITIONS_MB = $rtPositionsMb
$env:LARP_ARENA_KEEP = $arenaKeepMb
$env:LARP_MIPS_POOL = $mipsPoolMb
$env:LARP_SUBRENDER_WORKERS = $subrenderWorkers
$env:LARP_JOB_PRIO = $jobPrio
$env:LARP_DSTORAGE_PRIO = '0'
$env:LARP_IDLE_FLOOR_PRIO = '-1'
$env:LARP_ASYNC_PIPELINES = '1'
$env:LARP_PIPELINE_WAIT_MS = '16'
$env:LARP_MEMORY_ORPHANS = '1'
$env:LARP_SWAPCHAIN_BUFFERS = '3'
$env:LARP_FG_PACE_MADE = '0'
$env:LARP_CARD_TIMES = '0'

# Wave 7.3 / 7.5 toggles
$env:LARP_GPU_UPLOAD_POOL = if ($NoGpuUploadPool) { '0' } else { '1' }
$env:LARP_PRESERVE_SRV_DCC = if ($NoPreserveDcc) { '0' } else { '1' }
if (-not $NoEvenPacing) { $env:LARP_EVEN_PACING = '1' }
if ($AllowTearing)      { $env:LARP_TEARING = '1' }
if ($ForceStereo)       { $env:LARP_AUDIO_FORCE_STEREO = '1' }

# Display, scaling & frame-generation options
if ($DisplayMode -eq 'borderless') {
    $env:LARP_DISPLAY_MODE = 'borderless'
    $env:LARP_BORDERLESS_EXACT = '1'
}
if ($resVal)   { $env:LARP_RESOLUTION = $resVal }
if ($scaleVal) { $env:LARP_UPSCALER_SCALE = $scaleVal }
if ($frVal)    { $env:LARP_FRAME_RATE = $frVal }

if ($fgVal -eq 'xess2x') {
    $env:LARP_FRAME_GENERATOR = 'xess'
    $env:LARP_FRAME_GENERATION = '2x'
} elseif ($fgVal -eq 'xess3x') {
    $env:LARP_FRAME_GENERATOR = 'xess'
    $env:LARP_FRAME_GENERATION = '3x'
} elseif ($fgVal -eq 'xess4x') {
    $env:LARP_FRAME_GENERATOR = 'xess'
    $env:LARP_FRAME_GENERATION = '4x'
} elseif ($fgVal -eq 'fsr2x') {
    $env:LARP_FRAME_GENERATOR = 'fsr'
    $env:LARP_FRAME_GENERATION = '2x'
} elseif ($fgVal -eq 'dlss2x') {
    $env:LARP_FRAME_GENERATOR = 'dlss'
    $env:LARP_FRAME_GENERATION = '2x'
} elseif ($fgVal -eq 'mvfg2x') {
    $env:LARP_FRAME_GENERATOR = 'mvfg'
    $env:LARP_FRAME_GENERATION = '2x'
} elseif ($fgVal -in 'off', '2x', '3x', '4x') {
    $env:LARP_FRAME_GENERATION = $fgVal
}

if ($Overlay -eq 'mini') {
    $env:LARP_PERF_OVERLAY = 'mini'
} elseif ($Overlay -eq 'medium') {
    $env:LARP_PERF_OVERLAY = 'medium'
} else {
    $env:LARP_PERF_OVERLAY = '0'
}

$titleDisplay = if ($TitleExe) { $TitleExe } else { '<not-selected>' }
$argList = @('run', "`"$titleDisplay`"", '--execute')
if ($Console -eq 'series-s') { $argList += @('--console', 'series-s') }
if ($resolvedBudget -ne 'default') { $argList += @('--stream-budget', $resolvedBudget) }
if ($ExtraArgs.Trim()) {
    $extraTokens = $ExtraArgs.Trim() -split '\s+'
    $argList += @('--') + $extraTokens
}

Write-Host "VORTEX Runtime Launcher (GPL-3.0)"
Write-Host ("hardware: GPU='{0}' ({1}/{2}, {3} GB VRAM) | CPU={4}C/{5}T | RAM={6} GB | Display={7}x{8}@{9}Hz" -f `
    $hw.GpuName, $hw.Vendor, $hw.Arch, $hw.VramGb, $hw.Cores, $hw.Threads, $hw.RamGb, $hw.MonitorWidth, $hw.MonitorHeight, $hw.MonitorHz)
Write-Host ("profile:  {0} (auto={1}) | theme={2} | console={3} | budget={4}" -f `
    $activeProfile, $hw.DetectedProfile, $Theme, $Console, $resolvedBudget)
Write-Host ("sdk:      fsr={0} xess={1} dlss={2} amd_shaders={3}" -f `
    $(if ($hasFsr) { 'yes' } else { 'no' }), `
    $(if ($hasXess) { 'yes' } else { 'no' }), `
    $(if ($hasDlss) { 'yes' } else { 'no' }), `
    $(if ($hasAmdShaders) { 'yes' } else { 'no' }))

if ($DryRun) {
    Write-Host "dry-run:  exe=$vortexExe"
    Write-Host "dry-run:  args=$($argList -join ' ')"
    Get-ChildItem env:VORTEX_*, env:LARP_* -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
        Write-Host "  $($_.Name)=$($_.Value)"
    }
    exit 0
}

if (-not (Test-Path -LiteralPath $vortexExe)) {
    throw "Missing VORTEX binary at: $vortexExe"
}
if (-not $TitleExe -or -not (Test-Path -LiteralPath $TitleExe)) {
    throw "Select a valid Xbox Series title executable (.exe) first. Provided path: '$TitleExe'"
}

New-Item -ItemType Directory -Force -Path $cacheDir, $dataDir, $logsDir | Out-Null
$logFile = Join-Path $logsDir 'vortex.log'
$errFile = "$logFile.err"

Set-Location $here
$proc = Start-Process -FilePath $vortexExe -ArgumentList $argList -NoNewWindow -PassThru `
    -RedirectStandardOutput $logFile -RedirectStandardError $errFile
$null = $proc.Handle
$proc.WaitForExit()

if (Test-Path -LiteralPath $errFile) {
    Get-Content -LiteralPath $errFile | Add-Content -LiteralPath $logFile
    Remove-Item -LiteralPath $errFile -ErrorAction SilentlyContinue
}

Write-Host "vortex exited with code $($proc.ExitCode) (log: $logFile)"
exit $proc.ExitCode
