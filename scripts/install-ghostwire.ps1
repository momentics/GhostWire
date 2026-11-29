<#
.SYNOPSIS
    Скачивает и устанавливает библиотеку GhostWire на Linux и macOS.
.DESCRIPTION
    Загружает бинарные файлы GhostWire из GitHub Releases,
    проверяет контрольные суммы и распаковывает в libs/ghostwire/.
    Для Windows используется совместимая DLL из репозитория Desktop.
.PARAMETER Version
    Версия GhostWire для установки на Linux и macOS (по умолчанию 1.0.12).
.EXAMPLE
    .\scripts\install-ghostwire.ps1
    .\scripts\install-ghostwire.ps1 -Version "1.0.0"
#>

param(
    [string]$Version = "1.0.12"
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$installDir = Join-Path $repoRoot (Join-Path "libs" "ghostwire")
$releaseBase = "https://github.com/momentics/GhostWire.dist/releases/download/$Version"

# Определяем платформу и архитекту
if ($IsWindows -or ($PSVersionTable.PSVersion.Major -le 5)) {
    if (-not (Test-Path (Join-Path $installDir "ghostwire.dll") -PathType Leaf)) {
        throw "Bundled Windows DLL is missing. Restore libs/ghostwire/ghostwire.dll from this repository."
    }
    Write-Host "Using the bundled Windows 7 SP1 x64 library."
    return
} elseif ($IsMacOS) {
    $platform = "macos"
    $arch = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString().ToLower()
    if ($arch -eq "arm64") { $arch = "aarch64" }
    $binAsset = "ghostwire-${Version}-${platform}-${arch}.tar.gz"
    $libraryName = "libghostwire.dylib"
} elseif ($IsLinux) {
    $platform = "linux"
    $arch = "x86_64"
    $binAsset = "ghostwire-${Version}-${platform}-${arch}.tar.gz"
    $libraryName = "libghostwire.so"
} else {
    Write-Error "Неподдерживаемая платформа"
    exit 1
}

$shaAsset = "ghostwire-${Version}.sha256"

function Download-File {
    param([string]$Url, [string]$OutFile)
    Write-Host "  Загрузка: $Url"
    Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing
}

function Verify-Checksum {
    param([string]$File, [string]$ExpectedHash)
    $actualHash = (Get-FileHash -Path $File -Algorithm SHA256).Hash.ToLower()
    if ($actualHash -ne $ExpectedHash.ToLower()) {
        Write-Error "Контрольная сумма не совпадает для $File"
        return $false
    }
    return $true
}

$tempDir = New-Item -ItemType Directory -Path (
    Join-Path ([System.IO.Path]::GetTempPath()) ("ghostwire-install-" + [guid]::NewGuid())
)

try {
    Write-Host "Установка GhostWire v$Version..."

    # Скачиваем контрольные суммы
    Write-Host "`n[1/4] Загрузка контрольных сумм..."
    $shaFile = Join-Path $tempDir.FullName $shaAsset
    Download-File -Url "$releaseBase/$shaAsset" -OutFile $shaFile

    # Загружаем хеши в таблицу
    $shaContent = Get-Content $shaFile -Raw
    $hashes = @{}
    foreach ($line in $shaContent -split "`n") {
        $line = $line.Trim()
        if ($line -match '^([a-f0-9]+)\s+(.+)$') {
            $hashes[$matches[2]] = $matches[1]
        }
    }

    # Скачиваем бинарники
    Write-Host "`n[2/3] Загрузка бинарных файлов ($platform-$arch)..."
    $binFile = Join-Path $tempDir.FullName $binAsset
    Download-File -Url "$releaseBase/$binAsset" -OutFile $binFile

    # Верификация
    Write-Host "`n[3/3] Проверка контрольных сумм..."
    $binOk = $false

    foreach ($entry in $hashes.GetEnumerator()) {
        if ($entry.Key -eq $binAsset) {
            $binOk = Verify-Checksum -File $binFile -ExpectedHash $entry.Value
        }
    }

    if (-not $binOk) {
        Write-Error "Ошибка: контрольная сумма бинарных файлов не совпадает"
        exit 1
    }
    Write-Host "  Контрольные суммы совпали"

    # Распаковка
    Write-Host "`nРаспаковка файлов..."

    tar -xzf $binFile -C $tempDir.FullName
    if ($LASTEXITCODE -ne 0) {
        throw "Не удалось распаковать $binAsset"
    }
    $library = Get-ChildItem -LiteralPath $tempDir.FullName -Recurse -File -Filter $libraryName |
        Select-Object -First 1
    if (-not $library) {
        throw "$libraryName отсутствует в $binAsset"
    }
    New-Item -ItemType Directory -Path $installDir -Force | Out-Null
    Copy-Item -LiteralPath $library.FullName -Destination (Join-Path $installDir $libraryName) -Force
    Write-Host "`nGhostWire v$Version успешно установлен в: $installDir"
} finally {
    if ($tempDir.Parent.FullName -eq (Get-Item -LiteralPath ([IO.Path]::GetTempPath())).FullName) {
        Remove-Item -LiteralPath $tempDir.FullName -Recurse -Force
    }
}
