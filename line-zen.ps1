# ==============================================================================
# LINE Zen Mode — Windows 本機介面淨化與狀態還原管理工具 (單一 PowerShell 版)
# 適用：Windows 10 / 11 (NTFS 磁碟，Windows PowerShell 5.1 與 PowerShell 7+ 通用)
# 執行方式：
#   方式 A：在終端機 (PowerShell) 執行：
#       powershell -ExecutionPolicy Bypass -File .\line-zen.ps1
#   方式 B：若已允許本機腳本，直接右鍵「使用 PowerShell 執行」
# ==============================================================================

$ErrorActionPreference = "Continue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Write-Host "====================================================" -ForegroundColor Blue
Write-Host "    LINE Zen Mode — Windows 介面淨化與還原工具      " -ForegroundColor Blue
Write-Host "====================================================" -ForegroundColor Blue
Write-Host ""

# ------------------------------------------------------------------------------
# 輔助函式
# ------------------------------------------------------------------------------
function Test-AccountCacheDir {
    param([string]$DirName)
    return ($DirName -match '^[0-9a-fA-F]{40}$')
}

function Test-DirLocked {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    try {
        $acl = Get-Acl -LiteralPath $Path
        $everyoneSid = New-Object System.Security.Principal.SecurityIdentifier("S-1-1-0")
        foreach ($rule in $acl.Access) {
            if ($rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Deny) {
                try {
                    $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier])
                    if ($sid -eq $everyoneSid) { return $true }
                } catch {}
            }
        }
    } catch {}
    return $false
}

function Test-IsJpeg1280x720 {
    param([string]$FilePath)
    try {
        $stream = [System.IO.File]::OpenRead($FilePath)
        try {
            $maxRead = [Math]::Min($stream.Length, 65536)
            if ($maxRead -lt 20) { return $false }
            $buf = New-Object byte[] $maxRead
            $readLen = $stream.Read($buf, 0, $maxRead)
        } finally {
            $stream.Close()
        }

        # JPEG SOI magic: FF D8
        if ($readLen -lt 20 -or $buf[0] -ne 0xFF -or $buf[1] -ne 0xD8) {
            return $false
        }

        $i = 2
        while ($i + 1 -lt $readLen) {
            if ($buf[$i] -ne 0xFF) { break }
            while ($i -lt $readLen -and $buf[$i] -eq 0xFF) { $i++ }
            if ($i -ge $readLen) { break }
            $marker = $buf[$i]
            $i++

            # EOI (D9) or SOS (DA) -> stop
            if ($marker -eq 0xD9 -or $marker -eq 0xDA) { break }
            # Standalone markers without length
            if (($marker -ge 0xD0 -and $marker -le 0xD8) -or $marker -eq 0x01) { continue }

            if ($i + 1 -ge $readLen) { break }
            $segLen = ([int]$buf[$i] -shl 8) -bor [int]$buf[$i + 1]
            if ($segLen -lt 2) { break }

            # SOF0..SOF3, SOF5..SOF7, SOF9..SOF11, SOF13..SOF15
            $isSof = ($marker -in @(0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF))
            if ($isSof) {
                if ($i + 6 -lt $readLen) {
                    $height = ([int]$buf[$i + 3] -shl 8) -bor [int]$buf[$i + 4]
                    $width  = ([int]$buf[$i + 5] -shl 8) -bor [int]$buf[$i + 6]
                    return ($width -eq 1280 -and $height -eq 720)
                }
                break
            }

            $i += $segLen
        }
    } catch {}
    return $false
}

function Unlock-PathAcl {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    & icacls $Path /remove:d "*S-1-1-0" /T /C /Q | Out-Null
}

function Lock-PathAcl {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    # 確保子層繼承啟用，並對 Everyone (S-1-1-0) 拒絕 寫入(W)/刪除(D)/刪除子項(DC)，保留讀取權限
    & icacls $Path /inheritance:e /C /Q | Out-Null
    & icacls $Path /deny "*S-1-1-0:(OI)(CI)(W,D,DC)" /C /Q | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "  ⚠ 警告：設定 $Path 權限時回傳代碼 $LASTEXITCODE，請確認磁碟為 NTFS 且 LINE 已關閉。" -ForegroundColor Yellow
    }
}

function Lock-DataAd {
    param([string]$AdDir)
    if (-not (Test-Path -LiteralPath $AdDir)) {
        New-Item -ItemType Directory -Path $AdDir -Force | Out-Null
    }
    Unlock-PathAcl $AdDir

    # 清除 ReadOnly 並將 advertisement*.dat 歸零為 0 byte
    $datFiles = Get-ChildItem -LiteralPath $AdDir -Filter "advertisement*.dat" -File -Recurse -ErrorAction SilentlyContinue
    foreach ($f in $datFiles) {
        try {
            $f.IsReadOnly = $false
            [System.IO.File]::WriteAllBytes($f.FullName, [byte[]]@())
            $f.IsReadOnly = $true
        } catch {
            Write-Host "  ⚠ 無法清空 $($f.FullName)：$($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    # 確保所有子目錄開啟繼承，再從頂層套用拒絕寫入/刪除
    $subDirs = Get-ChildItem -LiteralPath $AdDir -Directory -Recurse -ErrorAction SilentlyContinue
    foreach ($sd in $subDirs) {
        & icacls $sd.FullName /inheritance:e /C /Q | Out-Null
    }
    Lock-PathAcl $AdDir
}

function Unlock-DataAd {
    param([string]$AdDir)
    if (Test-Path -LiteralPath $AdDir) {
        Unlock-PathAcl $AdDir
        $datFiles = Get-ChildItem -LiteralPath $AdDir -Filter "advertisement*.dat" -File -Recurse -ErrorAction SilentlyContinue
        foreach ($f in $datFiles) {
            try { $f.IsReadOnly = $false } catch {}
        }
        Write-Host "✓ Data\advertisement 已恢復預設讀寫" -ForegroundColor Green
    } else {
        Write-Host "- 找不到 Data\advertisement，跳過" -ForegroundColor Yellow
    }
}

function Unlock-CacheE {
    param([string]$CacheDir)
    $count = 0
    if (Test-Path -LiteralPath $CacheDir) {
        $accDirs = Get-ChildItem -LiteralPath $CacheDir -Directory -ErrorAction SilentlyContinue
        foreach ($acc in $accDirs) {
            if (-not (Test-AccountCacheDir $acc.Name)) { continue }
            $targetE = Join-Path $acc.FullName "e"
            if (Test-Path -LiteralPath $targetE) {
                Unlock-PathAcl $targetE
                $count++
            }
        }
    }
    Write-Host "✓ 已解除 $count 個帳號的 Cache\<帳號>\e 鎖定並恢復讀寫" -ForegroundColor Green
}

function Lock-CacheEPreserve {
    param([string]$CacheDir)
    $count = 0
    $buckets = @('0','1','2','3','4','5','6','7','8','9','a','b','c','d','e','f')

    if (Test-Path -LiteralPath $CacheDir) {
        $accDirs = Get-ChildItem -LiteralPath $CacheDir -Directory -ErrorAction SilentlyContinue
        foreach ($acc in $accDirs) {
            if (-not (Test-AccountCacheDir $acc.Name)) { continue }
            $targetE = Join-Path $acc.FullName "e"

            # 先解鎖，確保能建立缺少的分桶或清除舊廣告圖
            Unlock-PathAcl $targetE
            if (-not (Test-Path -LiteralPath $targetE)) {
                New-Item -ItemType Directory -Path $targetE -Force | Out-Null
            }
            foreach ($b in $buckets) {
                $bPath = Join-Path $targetE $b
                if (-not (Test-Path -LiteralPath $bPath)) {
                    New-Item -ItemType Directory -Path $bPath -Force | Out-Null
                }
                & icacls $bPath /inheritance:e /C /Q | Out-Null
            }

            # 選配：僅清除已快取的 1280x720 JPEG 橫幅廣告，保留表情貼與官方帳號圖片
            $candidates = Get-ChildItem -LiteralPath $targetE -File -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $_.Extension -ne ".eimg" -and $_.Length -gt 30720 }

            $adFiles = @()
            foreach ($c in $candidates) {
                if (Test-IsJpeg1280x720 $c.FullName) {
                    $adFiles += $c
                }
            }

            if ($adFiles.Count -gt 0) {
                $cleanAds = Read-Host "  偵測到 $($adFiles.Count) 張已快取的 1280x720 橫幅廣告圖，鎖定前是否一併清除？(Y/n)"
                if ($cleanAds -notmatch '^[Nn]$') {
                    foreach ($af in $adFiles) {
                        try {
                            $af.IsReadOnly = $false
                            Remove-Item -LiteralPath $af.FullName -Force -ErrorAction Stop
                        } catch {}
                    }
                    Write-Host "  ✓ 已清除 $($adFiles.Count) 張已快取的橫幅廣告圖 (其餘表情貼與 OA 圖片保留)" -ForegroundColor Green
                }
            }

            # 保留既有快取檔案可讀，鎖定 e 與 0~f 不可新建/修改/刪除
            Lock-PathAcl $targetE
            $count++
        }
    }
    Write-Host "✓ 已鎖定 $count 個帳號的 Cache\<帳號>\e\0~f (保留既有快取、禁止新建寫入)" -ForegroundColor Green
}

# ------------------------------------------------------------------------------
# 1. 偵測 Windows LINE 資料目錄與檔案系統
# ------------------------------------------------------------------------------
Write-Host "[1/3] 正在偵測 Windows LINE 資料夾..." -ForegroundColor Yellow

$targetLineDir = Join-Path $env:LOCALAPPDATA "LINE"
if (-not (Test-Path -LiteralPath $targetLineDir)) {
    Write-Host "未在預設路徑找到 LINE 資料夾 ($targetLineDir)。" -ForegroundColor Yellow
    $manualPath = Read-Host "請手動輸入 LINE AppData 路徑 (例如 C:\Users\你的名字\AppData\Local\LINE)"
    $manualPath = $manualPath.Trim('"').Trim()
    if (-not $manualPath -or -not (Test-Path -LiteralPath $manualPath)) {
        Write-Host "錯誤：找不到指定路徑！" -ForegroundColor Red
        Read-Host "按 Enter 鍵結束"
        exit 1
    }
    $targetLineDir = $manualPath
}

Write-Host "✓ 已定位目標：$targetLineDir" -ForegroundColor Green

# 檢查是否為 NTFS 磁碟
try {
    $driveLetter = (Split-Path -Qualifier $targetLineDir).TrimEnd(':')
    $vol = Get-Volume -DriveLetter $driveLetter -ErrorAction SilentlyContinue
    if ($vol -and $vol.FileSystem -ne "NTFS") {
        Write-Host "⚠ 警告：磁碟 ${driveLetter}:\ 的檔案系統是 $($vol.FileSystem)，非 NTFS 可能無法套用 icacls 權限鎖定！" -ForegroundColor Red
    }
} catch {}

$dataAdDir = Join-Path $targetLineDir "Data\advertisement"
$cacheDir  = Join-Path $targetLineDir "Cache"

# 顯示目前鎖定狀態
Write-Host ""
Write-Host "--- 目前環境鎖定狀態 ---" -ForegroundColor Cyan
if (Test-DirLocked $dataAdDir) {
    Write-Host "  Data\advertisement : 已鎖定 (NTFS Deny Write/Delete)" -ForegroundColor Green
} else {
    Write-Host "  Data\advertisement : 未鎖定" -ForegroundColor Yellow
}

if (Test-Path -LiteralPath $cacheDir) {
    $accDirs = Get-ChildItem -LiteralPath $cacheDir -Directory -ErrorAction SilentlyContinue
    $buckets = @('0','1','2','3','4','5','6','7','8','9','a','b','c','d','e','f')
    foreach ($acc in $accDirs) {
        if (-not (Test-AccountCacheDir $acc.Name)) { continue }
        $accShort = $acc.Name.Substring(0, 8) + "..."
        $lockedCnt = 0
        foreach ($b in $buckets) {
            $bPath = Join-Path $acc.FullName ("e\" + $b)
            if (Test-DirLocked $bPath) { $lockedCnt++ }
        }
        if ($lockedCnt -eq 16) {
            Write-Host "  Cache\$accShort\e : 嚴格鎖定 (16/16 桶已鎖)" -ForegroundColor Green
        } elseif ($lockedCnt -gt 0) {
            Write-Host "  Cache\$accShort\e : 部分鎖定 ($lockedCnt/16 桶已鎖)" -ForegroundColor Yellow
        } else {
            Write-Host "  Cache\$accShort\e : 未鎖定 (可正常寫入)" -ForegroundColor Yellow
        }
    }
}
Write-Host ""

# ------------------------------------------------------------------------------
# 2. 選擇操作模式 (1 / 2 / 3 / 4)
# ------------------------------------------------------------------------------
Write-Host "[2/3] 請選擇要執行的模式：" -ForegroundColor Yellow
Write-Host "  [1] 標準純淨模式 (僅鎖定 Data\advertisement，解鎖 Cache\*\e)" -ForegroundColor Green
Write-Host "      → 主視窗無廣告；貼圖、表情貼、官方帳號圖片 100% 正常 (社群頂部仍可能有廣告)"
Write-Host "  [2] 嚴格無廣告模式 (鎖定 Data\advertisement + 鎖定 Cache\<帳號>\e 全部 0~f，保留舊快取)" -ForegroundColor Cyan
Write-Host "      → 連社群新廣告一併擋掉；已快取的舊表情貼可正常看，需載入 OA 新圖時切回 [1] 即可"
Write-Host "  [3] 關閉 Zen 模式 (完整解除 Data\advertisement 與 Cache\*\e 鎖定並還原預設讀寫)" -ForegroundColor Yellow
Write-Host "  [4] 緊急修復整個 Cache (全數解除 Cache 的拒絕權限規則)" -ForegroundColor Red
Write-Host ""
$action = Read-Host "請輸入選項 [1/2/3/4]"

if ($action -notmatch '^[1234]$') {
    Write-Host "無效的選項，已取消操作。" -ForegroundColor Red
    Read-Host "按 Enter 鍵結束"
    exit 0
}

# 檢查是否正在執行 LINE
$lineProc = Get-Process -Name "LINE" -ErrorAction SilentlyContinue
if ($lineProc) {
    Write-Host ""
    Write-Host "⚠ 警告：偵測到 LINE 目前正在背景執行！" -ForegroundColor Yellow
    Write-Host "建議先從右下角系統匣完全結束 LINE 再調整狀態，以免檔案被佔用。"
    $cont = Read-Host "是否仍要繼續執行？(y/N)"
    if ($cont -notmatch '^[Yy]$') {
        exit 0
    }
}

# ------------------------------------------------------------------------------
# 3. 執行對應動作
# ------------------------------------------------------------------------------
Write-Host ""
Write-Host "[3/3] 正在套用設定..." -ForegroundColor Yellow
Write-Host ""

switch ($action) {
    "1" {
        Write-Host ">>> 步驟 A：淨化並鎖定 Data\advertisement 排程設定..."
        Lock-DataAd $dataAdDir
        Write-Host "✓ Data\advertisement 已進入純淨鎖定狀態" -ForegroundColor Green

        Write-Host ">>> 步驟 B：解除 Cache\<帳號>\e 鎖定 (確保表情貼與官方帳號圖片正常)..."
        Unlock-CacheE $cacheDir
    }
    "2" {
        Write-Host ">>> 步驟 A：淨化並鎖定 Data\advertisement 排程設定..."
        Lock-DataAd $dataAdDir
        Write-Host "✓ Data\advertisement 已進入純淨鎖定狀態" -ForegroundColor Green

        Write-Host ">>> 步驟 B：鎖定 Cache\<帳號>\e\0~f (保留既有快取、禁止新建寫入)..."
        Lock-CacheEPreserve $cacheDir
    }
    "3" {
        Write-Host ">>> 步驟 A：解除 Data\advertisement 鎖定..."
        Unlock-DataAd $dataAdDir

        Write-Host ">>> 步驟 B：解除 Cache\<帳號>\e 鎖定..."
        Unlock-CacheE $cacheDir
    }
    "4" {
        Write-Host ">>> 正在全數解除整個 Cache 資料夾的拒絕權限規則..."
        if (Test-Path -LiteralPath $cacheDir) {
            Unlock-PathAcl $cacheDir
            Write-Host "✓ 整個 Cache 資料夾已完全解鎖！" -ForegroundColor Green
        } else {
            Write-Host "錯誤：找不到 Cache 資料夾 ($cacheDir)" -ForegroundColor Red
            Read-Host "按 Enter 鍵結束"
            exit 1
        }
    }
}

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host " Zen Mode 設定完成！請重新啟動 LINE 驗證效果。      " -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Read-Host "按 Enter 鍵結束"
