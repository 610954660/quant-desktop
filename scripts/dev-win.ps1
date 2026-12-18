<#
.SYNOPSIS
    QuantDesktop Windows 热重载开发启动脚本

.DESCRIPTION
    自动注入 Rust / 便携 LLVM + xwin 工具链与代理白名单，启动 `tauri dev`：
    - 修改前端代码（src/）：Vite HMR 毫秒级热重载，无需重启窗口或重新打包；
    - 修改 Rust 代码（src-tauri/）：自动增量 debug 编译并重启窗口（无需打包安装包）。

.PARAMETER Target
    Rust 编译目标三元组，默认 x86_64-pc-windows-msvc（与宿主一致时不额外传 --target，
    直接复用 src-tauri/target/debug 缓存）。

.PARAMETER SkipInstall
    跳过 node_modules 检查与 npm ci。

.PARAMETER NoWatch
    透传 --no-watch 给 tauri dev：仅保留前端 Vite HMR，不监听 src-tauri 自动重编译。

.PARAMETER Release
    透传 --release 给 tauri dev（默认使用增量编译更快的 debug 模式）。

.PARAMETER CheckOnly
    仅执行环境、工具链、依赖与端口校验，不启动 tauri dev。

.PARAMETER ExtraArgs
    追加传递给 `npx tauri dev` 的其他参数。

.EXAMPLE
    .\scripts\dev-win.ps1
    .\scripts\dev-win.ps1 -NoWatch
#>
[CmdletBinding()]
param(
    [string]$Target = "x86_64-pc-windows-msvc",
    [switch]$SkipInstall,
    [switch]$NoWatch,
    [switch]$Release,
    [switch]$CheckOnly,
    [string[]]$ExtraArgs = @()
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
Set-Location $RootDir

. (Join-Path $PSScriptRoot "win-toolchain.ps1")

function Test-PortInUse([int]$Port) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $client.BeginConnect("127.0.0.1", $Port, $null, $null)
        if ($ar.AsyncWaitHandle.WaitOne(150)) {
            $client.EndConnect($ar)
            return $true
        }
        return $false
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

Write-Host "==================================================" -ForegroundColor Cyan
Write-Host "  QuantDesktop Windows 热重载开发模式 (tauri dev)" -ForegroundColor Cyan
Write-Host "==================================================" -ForegroundColor Cyan
Write-Info "项目目录: $RootDir"

# ── 1. 工具链与环境注入 ──
Write-Step "1/3 检查开发环境与工具链"
Initialize-WinToolchain -Target $Target

# ── 2. 前端依赖与端口检查 ──
Write-Step "2/3 检查前端依赖与开发端口"
if ($SkipInstall) {
    Write-Info "已跳过依赖安装（-SkipInstall）"
} elseif (-not (Test-Path (Join-Path $RootDir "node_modules"))) {
    Write-Info "未检测到 node_modules，执行 npm ci ..."
    & npm ci
    if ($LASTEXITCODE -ne 0) { throw "npm ci 失败" }
    Write-Ok "前端依赖安装完成"
} else {
    Write-Ok "node_modules 已就绪"
}

if (Test-PortInUse -Port 3000) {
    Write-Fail "127.0.0.1:3000 端口已被占用（Vite 开发服务需要固定占用 3000 端口）。"
    Write-Info "请先关闭占用 3000 端口的进程（例如已开启的 dev-win / vite 窗口），或执行："
    Write-Info "  netstat -ano | findstr :3000"
    exit 1
}
Write-Ok "开发端口 127.0.0.1:3000 可用"

$runningApp = Get-Process -Name "quant-desktop" -ErrorAction SilentlyContinue
if ($runningApp) {
    Write-Warn "检测到已有 quant-desktop 进程正在运行（PID: $(($runningApp.Id) -join ', ')）。"
    Write-Warn "开发模式与已安装版共用同一数据库与系统托盘，建议先退出已安装版本以避免混淆。"
}

if ($CheckOnly) {
    Write-Ok "开发环境校验通过（-CheckOnly）"
    exit 0
}

# ── 3. 启动 Tauri Dev 热重载 ──
Write-Step "3/3 启动 Tauri 热重载开发服务"
Write-Info "前端改动（src/）     -> Vite HMR 即时热更新（毫秒级，不重启窗口）"
if ($NoWatch) {
    Write-Info "Rust 改动（src-tauri）-> 已关闭自动监听（-NoWatch）"
} else {
    Write-Info "Rust 改动（src-tauri）-> 自动增量 debug 重编译并重启窗口（无需打包）"
}
Write-Info "停止开发服务         -> 在当前终端按 Ctrl+C（关闭主窗口默认会隐藏到托盘）"
Write-Host ""

$tauriArgs = @("tauri", "dev")
$hostTriple = Get-RustHostTriple
if (-not [string]::IsNullOrWhiteSpace($Target) -and $Target -ne $hostTriple) {
    $tauriArgs += @("--target", $Target)
}
if ($NoWatch) {
    $tauriArgs += "--no-watch"
}
if ($Release) {
    $tauriArgs += "--release"
}
if ($ExtraArgs.Count -gt 0) {
    $tauriArgs += $ExtraArgs
}

Write-Info "命令: npx $($tauriArgs -join ' ')"
& npx @tauriArgs
exit $LASTEXITCODE
