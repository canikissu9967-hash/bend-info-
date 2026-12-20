param(
    [Parameter(Mandatory = $true)][string]$ModelFile,
    [Parameter(Mandatory = $true)][string]$ModelId,
    [Parameter(Mandatory = $true)][string]$Title,
    [Parameter(Mandatory = $false)][string]$Client = "",
    [Parameter(Mandatory = $false)][string]$SizeText = "",
    [Parameter(Mandatory = $true)][string]$QrOutPath,
    [Parameter(Mandatory = $true)][string]$BaseUrl,
    [Parameter(Mandatory = $false)][string]$RepoDir = "C:\MK_3D_QR",
    [Parameter(Mandatory = $false)][switch]$AutoPush
)

$ErrorActionPreference = "Stop"

# Setup folders & debug log
$modelsDir = Join-Path $RepoDir "models"
if (-not (Test-Path $RepoDir)) { New-Item -ItemType Directory -Path $RepoDir -Force | Out-Null }
if (-not (Test-Path $modelsDir)) { New-Item -ItemType Directory -Path $modelsDir -Force | Out-Null }
$logPath = Join-Path $RepoDir "qr_debug.log"

function Write-Log([string]$msg) {
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Add-Content -Path $logPath -Value "[$ts] $msg" -Encoding UTF8
}

"--- QR Publish Run ($ModelId) ---" | Set-Content -Path $logPath -Encoding UTF8
Write-Log "ModelFile=$ModelFile"
Write-Log "QrOutPath=$QrOutPath"
Write-Log "BaseUrl=$BaseUrl"

# Validate input model file
if (-not (Test-Path $ModelFile)) {
    Write-Log "ERROR: ModelFile not found!"
    exit 2
}
$mSize = (Get-Item $ModelFile).Length
Write-Log "ModelFile size: $mSize bytes"

# Copy index.html from script folder if missing in RepoDir
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$srcIndex = Join-Path $scriptDir "index.html"
$dstIndex = Join-Path $RepoDir "index.html"
if ((Test-Path $srcIndex) -and (-not (Test-Path $dstIndex))) {
    Copy-Item -Path $srcIndex -Destination $dstIndex -Force
    Write-Log "Copied index.html to RepoDir"
}

# Copy 3D model file (.stl / .glb)
$ext = [System.IO.Path]::GetExtension($ModelFile).ToLower()
if ([string]::IsNullOrEmpty($ext)) { $ext = ".stl" }
$destModelName = "$ModelId$ext"
$destModelPath = Join-Path $modelsDir $destModelName
Copy-Item -Path $ModelFile -Destination $destModelPath -Force
Write-Log "Saved model to $destModelPath"

# Save metadata JSON for the web viewer
$meta = [ordered]@{
    id     = $ModelId
    file   = $destModelName
    title  = $Title
    client = $Client
    size   = $SizeText
    date   = (Get-Date -Format "dd-MM-yyyy")
}
$metaPath = Join-Path $modelsDir "$ModelId.json"
$meta | ConvertTo-Json -Depth 3 | Set-Content -Path $metaPath -Encoding UTF8
Write-Log "Saved metadata to $metaPath"

# Build final share URL
$cleanBase = $BaseUrl.Trim().TrimEnd("/")
$viewUrl = "$cleanBase/?m=$ModelId"
$urlLogPath = Join-Path $RepoDir "last_url.txt"
Set-Content -Path $urlLogPath -Value $viewUrl -Encoding UTF8
Write-Log "ViewUrl=$viewUrl"

# Ensure QR output directory exists
$qrDir = Split-Path -Parent $QrOutPath
if ($qrDir -and (-not (Test-Path $qrDir))) {
    New-Item -ItemType Directory -Path $qrDir -Force | Out-Null
}

# Generate crisp QR code PNG (3 fallbacks!)
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$encoded = [System.Uri]::EscapeDataString($viewUrl)
$qrDone = $false

# Priority 1: api.qrserver.com
if (-not $qrDone) {
    try {
        $qrApiUrl = "https://api.qrserver.com/v1/create-qr-code/?size=420x420&margin=12&ecc=M&data=$encoded"
        Invoke-WebRequest -Uri $qrApiUrl -OutFile $QrOutPath -UseBasicParsing -TimeoutSec 20
        if ((Test-Path $QrOutPath) -and ((Get-Item $QrOutPath).Length -gt 200)) {
            $qrDone = $true
            Write-Log "QR created via api.qrserver.com ($((Get-Item $QrOutPath).Length) bytes)"
        }
    } catch {
        Write-Log "qrserver failed: $($_.Exception.Message)"
    }
}

# Priority 2: quickchart.io
if (-not $qrDone) {
    try {
        $qrApiUrl2 = "https://quickchart.io/qr?size=420&margin=2&ecLevel=M&text=$encoded"
        Invoke-WebRequest -Uri $qrApiUrl2 -OutFile $QrOutPath -UseBasicParsing -TimeoutSec 20
        if ((Test-Path $QrOutPath) -and ((Get-Item $QrOutPath).Length -gt 200)) {
            $qrDone = $true
            Write-Log "QR created via quickchart.io ($((Get-Item $QrOutPath).Length) bytes)"
        }
    } catch {
        Write-Log "quickchart failed: $($_.Exception.Message)"
    }
}

# Priority 3: local Python qrcode fallback (offline)
if (-not $qrDone) {
    try {
        if (Get-Command python -ErrorAction SilentlyContinue) {
            $pyCode = "import qrcode; img=qrcode.make(r'''$viewUrl'''); img.save(r'''$QrOutPath''')"
            python -c $pyCode
            if ((Test-Path $QrOutPath) -and ((Get-Item $QrOutPath).Length -gt 200)) {
                $qrDone = $true
                Write-Log "QR created via local python qrcode"
            }
        } else {
            Write-Log "python not found for offline fallback"
        }
    } catch {
        Write-Log "python qrcode failed: $($_.Exception.Message)"
    }
}

# Also copy a backup copy into RepoDir\last_qr.png for easy manual check
if ($qrDone) {
    try {
        Copy-Item -Path $QrOutPath -Destination (Join-Path $RepoDir "last_qr.png") -Force
    } catch {}
}

# Optional auto-publish to GitHub Pages (never breaks QR PNG generation if git is missing)
if ($AutoPush) {
    $gitExe = $null
    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    if ($gitCmd) {
        $gitExe = $gitCmd.Source
    } elseif (Test-Path "C:\Program Files\Git\cmd\git.exe") {
        $gitExe = "C:\Program Files\Git\cmd\git.exe"
    } elseif (Test-Path "C:\Program Files (x86)\Git\cmd\git.exe") {
        $gitExe = "C:\Program Files (x86)\Git\cmd\git.exe"
    }

    $gitDir = Join-Path $RepoDir ".git"
    if (-not $gitExe) {
        Write-Log "SKIP git push: git not installed"
    } elseif (-not (Test-Path $gitDir)) {
        Write-Log "SKIP git push: .git folder not found in $RepoDir"
    } else {
        Push-Location $RepoDir
        $prevEAP = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            & $gitExe add "index.html" "models/$destModelName" "models/$ModelId.json" 2>&1 | ForEach-Object { Write-Log "git add: $_" }
            & $gitExe commit -m "Add 3D model $ModelId ($Title)" 2>&1 | ForEach-Object { Write-Log "git commit: $_" }
            & $gitExe push -u origin main 2>&1 | ForEach-Object { Write-Log "git push: $_" }
            Write-Log "git push exit code: $LASTEXITCODE"
        } catch {
            Write-Log "git push failed: $($_.Exception.Message)"
        } finally {
            $ErrorActionPreference = $prevEAP
            Pop-Location
        }
    }
}

if (-not $qrDone) {
    Write-Log "ERROR: All QR generators failed!"
    exit 1
}

Write-Log "DONE OK"
Write-Output "OK|$viewUrl"
exit 0
