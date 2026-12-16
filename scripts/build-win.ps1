<#
.SYNOPSIS
    QuantDesktop Windows 一键构建脚本

.DESCRIPTION
    自动完成环境校验、代理探测、前端依赖安装、类型检查与单元测试、
    Tauri Windows 安装包构建（NSIS .exe / WiX .msi）以及绿色便携版 ZIP 打包。

.PARAMETER Bundles
    指定 Tauri 打包目标（如 "nsis"、"msi"、"nsis,msi"）。留空使用 tauri.conf.json 默认值（all）。

.PARAMETER Target
    Rust 编译目标三元组，默认 x86_64-pc-windows-msvc。

.PARAMETER SkipTests
    跳过前端类型检查（vue-tsc）与单元测试（vitest）。

.PARAMETER SkipInstall
    跳过 node_modules 检查与 npm ci。

.PARAMETER Clean
    强制重新执行 npm ci。

.PARAMETER NoPortable
    跳过绿色便携版（portable.zip）打包。

.PARAMETER Unsigned
    强制关闭 updater 签名产物（本地构建无需私钥）。

.EXAMPLE
    .\scripts\build-win.ps1
    .\scripts\build-win.ps1 -Bundles nsis -SkipTests
#>
[CmdletBinding()]
param(
    [string]$Bundles = "",
    [string]$Target = "x86_64-pc-windows-msvc",
    [switch]$SkipTests,
    [switch]$SkipInstall,
    [switch]$Clean,
    [switch]$NoPortable,
    [switch]$Unsigned
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
Set-Location $RootDir

function Write-Step([string]$Message) {
    Write-Host ""
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Info([string]$Message) {
    Write-Host "    $Message" -ForegroundColor Gray
}

function Write-Ok([string]$Message) {
    Write-Host "    [OK] $Message" -ForegroundColor Green
}

function Write-Warn([string]$Message) {
    Write-Host "    [WARN] $Message" -ForegroundColor Yellow
}

function Write-Fail([string]$Message) {
    Write-Host "    [ERROR] $Message" -ForegroundColor Red
}

function Ensure-PathContains([string]$Dir) {
    if ([string]::IsNullOrWhiteSpace($Dir) -or -not (Test-Path $Dir)) {
        return
    }
    $parts = $env:PATH -split ';'
    if (-not ($parts | Where-Object { $_.TrimEnd('\') -ieq $Dir.TrimEnd('\') })) {
        $env:PATH = "$Dir;$env:PATH"
    }
}

function Detect-LocalProxy {
    if ($env:HTTPS_PROXY -or $env:https_proxy -or $env:HTTP_PROXY -or $env:http_proxy) {
        $existing = $env:HTTPS_PROXY
        if (-not $existing) { $existing = $env:https_proxy }
        if (-not $existing) { $existing = $env:HTTP_PROXY }
        if (-not $existing) { $existing = $env:http_proxy }
        Write-Info "已配置代理: $existing"
        return
    }

    $ports = @(7897, 7890, 10809, 10808, 7891, 1080, 8118, 8080, 1087, 4780)
    foreach ($port in $ports) {
        $client = New-Object System.Net.Sockets.TcpClient
        try {
            $ar = $client.BeginConnect("127.0.0.1", $port, $null, $null)
            if ($ar.AsyncWaitHandle.WaitOne(150)) {
                $client.EndConnect($ar)
                $proxy = "http://127.0.0.1:$port"
                $env:HTTPS_PROXY = $proxy
                $env:HTTP_PROXY = $proxy
                Write-Info "自动探测到本地代理: $proxy"
                return
            }
        } catch {
            # ignore unreachable port
        } finally {
            $client.Close()
        }
    }
    Write-Info "未检测到本地代理，将使用直连网络"
}

function Find-MsvcToolchain {
    if (Get-Command cl.exe -ErrorAction SilentlyContinue) {
        return "cl.exe (PATH)"
    }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        $installPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
        if (-not [string]::IsNullOrWhiteSpace($installPath)) {
            return "Visual Studio ($installPath)"
        }
    }
    return $null
}

function Configure-PortableMsvcIfAvailable {
    # 若未安装 Visual Studio Build Tools，但本地存在便携 LLVM + xwin Windows SDK，自动注入编译环境变量
    $buildToolsRoot = if ($env:QUANT_WIN_TOOLS_DIR) {
        $env:QUANT_WIN_TOOLS_DIR
    } else {
        Join-Path $env:LOCALAPPDATA "quant-desktop-build"
    }
    $xwinDir = Join-Path $buildToolsRoot "xwin"
    $llvmBin = Join-Path $buildToolsRoot "llvm\bin"

    if (Test-Path $llvmBin) {
        Ensure-PathContains $llvmBin
    }

    $clangCl = Get-Command clang-cl.exe -ErrorAction SilentlyContinue
    $lldLink = Get-Command lld-link.exe -ErrorAction SilentlyContinue
    $llvmLib = Get-Command llvm-lib.exe -ErrorAction SilentlyContinue
    $llvmRc  = Get-Command llvm-rc.exe  -ErrorAction SilentlyContinue

    $crtInc = Join-Path $xwinDir "crt\include"
    $sdkInc = Join-Path $xwinDir "sdk\include"
    $crtLib = Join-Path $xwinDir "crt\lib\x86_64"
    $sdkUmLib = Join-Path $xwinDir "sdk\lib\um\x86_64"
    $sdkUcrtLib = Join-Path $xwinDir "sdk\lib\ucrt\x86_64"

    if ($clangCl -and $lldLink -and $llvmLib -and (Test-Path $crtInc) -and (Test-Path $crtLib) -and (Test-Path $sdkUmLib)) {
        $incPaths = @(
            $crtInc,
            (Join-Path $sdkInc "ucrt"),
            (Join-Path $sdkInc "um"),
            (Join-Path $sdkInc "shared")
        ) | Where-Object { Test-Path $_ }

        $libPaths = @($crtLib, $sdkUmLib, $sdkUcrtLib) | Where-Object { Test-Path $_ }

        $env:INCLUDE = $incPaths -join ';'
        $env:LIB = $libPaths -join ';'
        $env:CC = $clangCl.Source
        $env:CXX = $clangCl.Source
        $env:AR = $llvmLib.Source
        $env:CC_x86_64_pc_windows_msvc = $clangCl.Source
        $env:CXX_x86_64_pc_windows_msvc = $clangCl.Source
        $env:AR_x86_64_pc_windows_msvc = $llvmLib.Source
        $env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER = $lldLink.Source

        $clFlags = ($incPaths | ForEach-Object { "/imsvc`"$_`"" }) -join ' '
        $env:CFLAGS = $clFlags
        $env:CXXFLAGS = $clFlags
        $env:CFLAGS_x86_64_pc_windows_msvc = $clFlags
        $env:CXXFLAGS_x86_64_pc_windows_msvc = $clFlags

        if ($llvmRc) {
            $env:RC = $llvmRc.Source
            $env:RC_x86_64_pc_windows_msvc = $llvmRc.Source
        }

        $libRustFlags = ($libPaths | ForEach-Object { "-L native=$_" }) -join ' '
        if ([string]::IsNullOrWhiteSpace($env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS)) {
            $env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS = $libRustFlags
        } elseif ($env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS -notlike "*$crtLib*") {
            $env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS = "$($env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS) $libRustFlags"
        }

        return "Portable LLVM + xwin ($xwinDir)"
    }
    return $null
}

$startTime = Get-Date
$overrideConfigPath = $null

try {
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host "  QuantDesktop Windows 一键构建" -ForegroundColor Cyan
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Info "项目目录: $RootDir"
    Write-Info "编译目标: $Target"

    # ── 1. 环境与工具链校验 ──
    Write-Step "1/6 检查构建环境与代理"

    Ensure-PathContains (Join-Path $env:USERPROFILE ".cargo\bin")
    Detect-LocalProxy

    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    $npmCmd = Get-Command npm -ErrorAction SilentlyContinue
    if (-not $nodeCmd -or -not $npmCmd) {
        Write-Fail "未找到 Node.js / npm，请先安装 Node.js 20+ 后重试。"
        exit 1
    }
    Write-Ok "Node.js $(& node -v) / npm $(& npm -v)"

    $rustcCmd = Get-Command rustc -ErrorAction SilentlyContinue
    $cargoCmd = Get-Command cargo -ErrorAction SilentlyContinue
    if (-not $rustcCmd -or -not $cargoCmd) {
        Write-Fail "未找到 Rust 工具链（rustc / cargo）。"
        Write-Info "请安装 Rust（https://rustup.rs/）或运行:"
        Write-Info "  winget install Rustlang.Rustup"
        exit 1
    }
    Write-Ok "$(& rustc -V) / $(& cargo -V)"

    if ($Target -like "*-msvc") {
        $msvc = Find-MsvcToolchain
        if (-not $msvc) {
            $msvc = Configure-PortableMsvcIfAvailable
        }
        if (-not $msvc) {
            Write-Fail "未检测到 Visual Studio C++ Build Tools（MSVC）或便携 Windows SDK。"
            Write-Info "请安装 Visual Studio 2022 Build Tools（勾选「使用 C++ 的桌面开发」）："
            Write-Info "  winget install Microsoft.VisualStudio.2022.BuildTools --override `"--wait --passive --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended`""
            exit 1
        }
        Write-Ok "C/C++ 工具链: $msvc"
    }

    # 检查并补齐 Rust Target
    $rustupCmd = Get-Command rustup -ErrorAction SilentlyContinue
    if ($rustupCmd) {
        $installedTargets = & rustup target list --installed 2>$null
        if (-not ($installedTargets -contains $Target)) {
            Write-Info "正在安装 Rust target: $Target ..."
            & rustup target add $Target
            if ($LASTEXITCODE -ne 0) { throw "rustup target add $Target 失败" }
        }
    }

    # ── 2. 安装前端依赖 ──
    Write-Step "2/6 检查前端依赖"
    if ($SkipInstall) {
        Write-Info "已跳过依赖安装（-SkipInstall）"
    } elseif ($Clean -or -not (Test-Path (Join-Path $RootDir "node_modules"))) {
        Write-Info "执行 npm ci ..."
        & npm ci
        if ($LASTEXITCODE -ne 0) { throw "npm ci 失败" }
        Write-Ok "前端依赖安装完成"
    } else {
        Write-Ok "node_modules 已就绪（如需重装请加 -Clean）"
    }

    # ── 3. 类型检查与单元测试 ──
    Write-Step "3/6 前端类型检查与单元测试"
    if ($SkipTests) {
        Write-Info "已跳过检查与测试（-SkipTests）"
    } else {
        Write-Info "运行 vue-tsc --noEmit ..."
        & npx vue-tsc --noEmit
        if ($LASTEXITCODE -ne 0) { throw "vue-tsc 类型检查失败" }
        Write-Ok "TypeScript 类型检查通过"

        Write-Info "运行 npm test ..."
        & npm test
        if ($LASTEXITCODE -ne 0) { throw "单元测试失败" }
        Write-Ok "前端单元测试通过"
    }

    # ── 4. 签名配置检查 ──
    Write-Step "4/6 检查更新签名配置"
    $defaultKeyPath = Join-Path $env:USERPROFILE ".tauri\quant-desktop.key"
    if (-not $Unsigned -and [string]::IsNullOrWhiteSpace($env:TAURI_SIGNING_PRIVATE_KEY) -and (Test-Path $defaultKeyPath)) {
        $env:TAURI_SIGNING_PRIVATE_KEY = (Get-Content $defaultKeyPath -Raw).Trim()
        Write-Ok "已自动加载签名私钥: $defaultKeyPath"
    }

    $tauriArgs = @("tauri", "build", "--target", $Target)
    if (-not [string]::IsNullOrWhiteSpace($Bundles)) {
        $tauriArgs += @("--bundles", $Bundles)
    }

    if ($Unsigned -or [string]::IsNullOrWhiteSpace($env:TAURI_SIGNING_PRIVATE_KEY)) {
        Write-Warn "未检测到 TAURI_SIGNING_PRIVATE_KEY，本地构建将自动关闭 updater 签名产物（不影响安装包与便携版生成）"
        $overrideConfigPath = Join-Path $env:TEMP ("quant-desktop-tauri-override-{0}.json" -f $PID)
        '{"bundle":{"createUpdaterArtifacts":false}}' | Set-Content -Path $overrideConfigPath -Encoding UTF8
        $tauriArgs += @("--config", $overrideConfigPath)
    } else {
        Write-Ok "已启用 updater 签名产物构建"
    }

    # ── 5. 执行 Tauri Windows 构建 ──
    Write-Step "5/6 执行 Tauri Windows 生产构建"
    Write-Info "命令: npx $($tauriArgs -join ' ')"
    & npx @tauriArgs
    if ($LASTEXITCODE -ne 0) { throw "tauri build 失败（退出码 $LASTEXITCODE）" }
    Write-Ok "Tauri 构建完成"

    # ── 6. 打包绿色便携版 ZIP ──
    $releaseDir = Join-Path $RootDir "src-tauri\target\$Target\release"
    $bundleDir = Join-Path $releaseDir "bundle"
    $exePath = Join-Path $releaseDir "quant-desktop.exe"
    $pkgJson = Get-Content (Join-Path $RootDir "package.json") -Raw | ConvertFrom-Json
    $version = $pkgJson.version
    $portableZipPath = $null

    Write-Step "6/6 打包绿色便携版 ZIP"
    if ($NoPortable) {
        Write-Info "已跳过便携版打包（-NoPortable）"
    } elseif (Test-Path $exePath) {
        $stagingDir = Join-Path $env:TEMP ("quant-desktop-portable-{0}" -f $PID)
        if (Test-Path $stagingDir) { Remove-Item $stagingDir -Recurse -Force }
        $null = New-Item -ItemType Directory -Force -Path $stagingDir
        try {
            Copy-Item $exePath -Destination (Join-Path $stagingDir "quant-desktop.exe")
            $null = New-Item -ItemType File -Force -Path (Join-Path $stagingDir "portable.dat")
            $null = New-Item -ItemType Directory -Force -Path $bundleDir
            $zipName = "quant-desktop_${version}_x64-portable.zip"
            $portableZipPath = Join-Path $bundleDir $zipName
            if (Test-Path $portableZipPath) { Remove-Item $portableZipPath -Force }
            Compress-Archive -Path (Join-Path $stagingDir "*") -DestinationPath $portableZipPath -CompressionLevel Optimal
            Write-Ok "便携版已生成: $portableZipPath"
        } finally {
            if (Test-Path $stagingDir) { Remove-Item $stagingDir -Recurse -Force }
        }
    } else {
        Write-Warn "未找到 $exePath，跳过便携版打包"
    }

    # ── 产物汇总 ──
    $elapsed = (Get-Date) - $startTime
    Write-Host ""
    Write-Host "==================================================" -ForegroundColor Green
    Write-Host ("  构建成功！耗时 {0:mm} 分 {0:ss} 秒" -f $elapsed) -ForegroundColor Green
    Write-Host "==================================================" -ForegroundColor Green

    $artifacts = @()
    if (Test-Path $exePath) {
        $artifacts += Get-Item $exePath
    }
    if (Test-Path $bundleDir) {
        $artifacts += Get-ChildItem -Path $bundleDir -Recurse -File |
            Where-Object { $_.Extension -in @(".exe", ".msi", ".zip") }
    }

    if ($artifacts.Count -gt 0) {
        Write-Host ""
        Write-Host "构建产物清单:" -ForegroundColor Cyan
        foreach ($file in ($artifacts | Sort-Object FullName -Unique)) {
            $sizeMb = [Math]::Round($file.Length / 1MB, 2)
            Write-Host ("  - [{0,6:N2} MB] {1}" -f $sizeMb, $file.FullName)
        }
    }
} finally {
    if ($overrideConfigPath -and (Test-Path $overrideConfigPath)) {
        Remove-Item $overrideConfigPath -Force -ErrorAction SilentlyContinue
    }
}
