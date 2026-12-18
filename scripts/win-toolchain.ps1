# scripts/win-toolchain.ps1
# Windows 本地开发（dev-win.ps1）与打包（build-win.ps1）共用的工具链探测与环境注入逻辑。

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

function Ensure-NoProxyDefaults {
    # 避免本地回环（Vite HMR / Tauri devUrl）与国内行情接口误走本地代理。
    $required = @(
        "localhost",
        "127.0.0.1",
        "::1",
        "sinajs.cn",
        "sina.com.cn",
        "gtimg.cn",
        "gu.qq.com",
        "qq.com",
        "eastmoney.com"
    )
    $existing = if ($env:NO_PROXY) { $env:NO_PROXY } elseif ($env:no_proxy) { $env:no_proxy } else { "" }
    $items = New-Object System.Collections.Generic.List[string]
    foreach ($entry in ($existing -split ',')) {
        $trimmed = $entry.Trim()
        if ($trimmed -and -not ($items -contains $trimmed)) {
            $items.Add($trimmed)
        }
    }
    foreach ($entry in $required) {
        if (-not ($items | Where-Object { $_ -ieq $entry })) {
            $items.Add($entry)
        }
    }
    $joined = $items -join ','
    $env:NO_PROXY = $joined
    $env:no_proxy = $joined
}

function Detect-LocalProxy {
    if ($env:HTTPS_PROXY -or $env:https_proxy -or $env:HTTP_PROXY -or $env:http_proxy) {
        $existing = $env:HTTPS_PROXY
        if (-not $existing) { $existing = $env:https_proxy }
        if (-not $existing) { $existing = $env:HTTP_PROXY }
        if (-not $existing) { $existing = $env:http_proxy }
        Ensure-NoProxyDefaults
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
                Ensure-NoProxyDefaults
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

function Get-RustHostTriple {
    $hostLine = (& rustc -vV 2>$null) | Where-Object { $_ -like "host:*" } | Select-Object -First 1
    if ($hostLine) {
        return ($hostLine -replace '^host:\s*', '').Trim()
    }
    return $null
}

function Initialize-WinToolchain {
    param(
        [string]$Target = "x86_64-pc-windows-msvc"
    )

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

    $rustupCmd = Get-Command rustup -ErrorAction SilentlyContinue
    if ($rustupCmd) {
        $installedTargets = & rustup target list --installed 2>$null
        if (-not ($installedTargets -contains $Target)) {
            Write-Info "正在安装 Rust target: $Target ..."
            & rustup target add $Target
            if ($LASTEXITCODE -ne 0) { throw "rustup target add $Target 失败" }
        }
    }
}
