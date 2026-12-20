param(
    [Parameter(Mandatory = $false)][string]$ModelFile = "",
    [Parameter(Mandatory = $false)][string]$ModelId = "",
    [Parameter(Mandatory = $false)][string]$Title = "",
    [Parameter(Mandatory = $false)][string]$Client = "",
    [Parameter(Mandatory = $false)][string]$SizeText = "",
    [Parameter(Mandatory = $false)][string]$WeightKg = "",
    [Parameter(Mandatory = $false)][string]$PartOf = "",
    [Parameter(Mandatory = $false)][string]$Pin = "",
    [Parameter(Mandatory = $false)][string]$QrOutPath = "",
    [Parameter(Mandatory = $false)][string]$BaseUrl = "",
    [Parameter(Mandatory = $false)][string]$RepoDir = "C:\MK_3D_QR",
    [Parameter(Mandatory = $false)][switch]$AutoPush,
    [Parameter(Mandatory = $false)][switch]$SkipPush,
    [Parameter(Mandatory = $false)][switch]$PushAllOnly
)

$ErrorActionPreference = "Stop"

$modelsDir = Join-Path $RepoDir "models"
if (-not (Test-Path $RepoDir)) { New-Item -ItemType Directory -Path $RepoDir -Force | Out-Null }
if (-not (Test-Path $modelsDir)) { New-Item -ItemType Directory -Path $modelsDir -Force | Out-Null }
$logPath = Join-Path $RepoDir "qr_debug.log"

function Write-Log([string]$msg) {
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Add-Content -Path $logPath -Value "[$ts] $msg" -Encoding UTF8
}

function Find-GitExe {
    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    if ($gitCmd) { return $gitCmd.Source }
    if (Test-Path "C:\Program Files\Git\cmd\git.exe") { return "C:\Program Files\Git\cmd\git.exe" }
    if (Test-Path "C:\Program Files (x86)\Git\cmd\git.exe") { return "C:\Program Files (x86)\Git\cmd\git.exe" }
    return $null
}

function Invoke-GitPushAll([string]$repo, [string]$commitMsg) {
    $gitExe = Find-GitExe
    $gitDir = Join-Path $repo ".git"
    if (-not $gitExe) {
        Write-Log "SKIP git push: git not installed"
        return $false
    }
    if (-not (Test-Path $gitDir)) {
        Write-Log "SKIP git push: .git folder not found in $repo"
        return $false
    }
    Push-Location $repo
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & $gitExe add "index.html" "models" 2>&1 | ForEach-Object { Write-Log "git add: $_" }
        & $gitExe commit -m $commitMsg 2>&1 | ForEach-Object { Write-Log "git commit: $_" }
        & $gitExe push -u origin main 2>&1 | ForEach-Object { Write-Log "git push: $_" }
        Write-Log "git push exit code: $LASTEXITCODE"
        return ($LASTEXITCODE -eq 0)
    } catch {
        Write-Log "git push failed: $($_.Exception.Message)"
        return $false
    } finally {
        $ErrorActionPreference = $prevEAP
        Pop-Location
    }
}

# Batch push mode (used once at the end of macro after exporting assembly + part QRs!)
if ($PushAllOnly) {
    Write-Log "--- Batch Git Push Start ---"
    $ok = Invoke-GitPushAll -repo $RepoDir -commitMsg "Publish 3D viewer models batch ($(Get-Date -Format 'dd-MM-yyyy HH:mm'))"
    if ($ok) {
        Write-Log "Batch push OK"
        Write-Output "PUSH_OK"
        exit 0
    } else {
        Write-Log "Batch push finished with warnings"
        exit 1
    }
}

if ([string]::IsNullOrWhiteSpace($ModelFile) -or [string]::IsNullOrWhiteSpace($ModelId)) {
    Write-Log "ERROR: ModelFile and ModelId are required."
    exit 2
}

Write-Log "--- QR Publish ($ModelId | $Title) ---"

if (-not (Test-Path $ModelFile)) {
    Write-Log "ERROR: ModelFile not found: $ModelFile"
    exit 2
}

# Copy index.html if missing in RepoDir
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$srcIndex = Join-Path $scriptDir "index.html"
$dstIndex = Join-Path $RepoDir "index.html"
if ((Test-Path $srcIndex) -and (-not (Test-Path $dstIndex))) {
    Copy-Item -Path $srcIndex -Destination $dstIndex -Force
}

# Copy 3D model file (.glb / .stl)
$ext = [System.IO.Path]::GetExtension($ModelFile).ToLower()
if ([string]::IsNullOrEmpty($ext)) { $ext = ".glb" }
$destModelName = "$ModelId$ext"
$destModelPath = Join-Path $modelsDir $destModelName
Copy-Item -Path $ModelFile -Destination $destModelPath -Force
Write-Log "Saved $destModelPath ($((Get-Item $destModelPath).Length) bytes)"

# Optional SHA-256 PIN hash (never stores plaintext PIN!)
$pinHash = ""
if (-not [string]::IsNullOrWhiteSpace($Pin)) {
    $cleanPin = $Pin.Trim()
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($cleanPin)
    $hashBytes = $sha.ComputeHash($bytes)
    $pinHash = ($hashBytes | ForEach-Object { $_.ToString("x2") }) -join ""
    $sha.Dispose()
}

# Save metadata JSON for the web viewer
$meta = [ordered]@{
    id       = $ModelId
    file     = $destModelName
    title    = $Title
    client   = $Client
    size     = $SizeText
    weightKg = $WeightKg
    partOf   = $PartOf
    date     = (Get-Date -Format "dd-MM-yyyy")
}
if ($pinHash -ne "") { $meta["pinHash"] = $pinHash }
$metaPath = Join-Path $modelsDir "$ModelId.json"
$meta | ConvertTo-Json -Depth 3 | Set-Content -Path $metaPath -Encoding UTF8

# Build final share URL
$cleanBase = $BaseUrl.Trim().TrimEnd("/")
$viewUrl = "$cleanBase/?m=$ModelId"
if ([string]::IsNullOrWhiteSpace($PartOf)) {
    Set-Content -Path (Join-Path $RepoDir "last_url.txt") -Value $viewUrl -Encoding UTF8
}

# Ensure QR output directory exists
$qrDir = Split-Path -Parent $QrOutPath
if ($qrDir -and (-not (Test-Path $qrDir))) {
    New-Item -ItemType Directory -Path $qrDir -Force | Out-Null
}

# Generate crisp QR code PNG (3 fallbacks!)
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$encoded = [System.Uri]::EscapeDataString($viewUrl)
$qrDone = $false

if (-not $qrDone) {
    try {
        $qrApiUrl = "https://api.qrserver.com/v1/create-qr-code/?size=420x420&margin=10&ecc=M&data=$encoded"
        Invoke-WebRequest -Uri $qrApiUrl -OutFile $QrOutPath -UseBasicParsing -TimeoutSec 20
        if ((Test-Path $QrOutPath) -and ((Get-Item $QrOutPath).Length -gt 200)) {
            $qrDone = $true
            Write-Log "QR OK via qrserver"
        }
    } catch {
        Write-Log "qrserver failed: $($_.Exception.Message)"
    }
}

if (-not $qrDone) {
    try {
        $qrApiUrl2 = "https://quickchart.io/qr?size=420&margin=2&ecLevel=M&text=$encoded"
        Invoke-WebRequest -Uri $qrApiUrl2 -OutFile $QrOutPath -UseBasicParsing -TimeoutSec 20
        if ((Test-Path $QrOutPath) -and ((Get-Item $QrOutPath).Length -gt 200)) {
            $qrDone = $true
            Write-Log "QR OK via quickchart"
        }
    } catch {
        Write-Log "quickchart failed: $($_.Exception.Message)"
    }
}

if (-not $qrDone) {
    try {
        if (Get-Command python -ErrorAction SilentlyContinue) {
            $pyCode = "import qrcode; img=qrcode.make(r'''$viewUrl'''); img.save(r'''$QrOutPath''')"
            python -c $pyCode
            if ((Test-Path $QrOutPath) -and ((Get-Item $QrOutPath).Length -gt 200)) {
                $qrDone = $true
                Write-Log "QR OK via python qrcode"
            }
        }
    } catch {
        Write-Log "python qrcode failed: $($_.Exception.Message)"
    }
}

if ($qrDone -and [string]::IsNullOrWhiteSpace($PartOf)) {
    try { Copy-Item -Path $QrOutPath -Destination (Join-Path $RepoDir "last_qr.png") -Force } catch {}
}

# Optional single-item push (skipped during batch part exports)
if ($AutoPush -and (-not $SkipPush)) {
    Invoke-GitPushAll -repo $RepoDir -commitMsg "Add 3D model $ModelId ($Title)" | Out-Null
}

if (-not $qrDone) {
    Write-Log "ERROR: All QR generators failed!"
    exit 1
}

Write-Output "OK|$viewUrl"
exit 0
