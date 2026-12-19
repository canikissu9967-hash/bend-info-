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

# Ensure viewer repo folders exist
$modelsDir = Join-Path $RepoDir "models"
if (-not (Test-Path $RepoDir)) { New-Item -ItemType Directory -Path $RepoDir -Force | Out-Null }
if (-not (Test-Path $modelsDir)) { New-Item -ItemType Directory -Path $modelsDir -Force | Out-Null }

# Copy index.html from script folder if missing in RepoDir
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$srcIndex = Join-Path $scriptDir "index.html"
$dstIndex = Join-Path $RepoDir "index.html"
if ((Test-Path $srcIndex) -and (-not (Test-Path $dstIndex))) {
    Copy-Item -Path $srcIndex -Destination $dstIndex -Force
}

# Copy 3D model file (.stl / .glb)
$ext = [System.IO.Path]::GetExtension($ModelFile).ToLower()
if ([string]::IsNullOrEmpty($ext)) { $ext = ".stl" }
$destModelName = "$ModelId$ext"
$destModelPath = Join-Path $modelsDir $destModelName
Copy-Item -Path $ModelFile -Destination $destModelPath -Force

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

# Build final share URL
$cleanBase = $BaseUrl.TrimEnd("/")
$viewUrl = "$cleanBase/?m=$ModelId"

# Save URL log for reference
$urlLogPath = Join-Path $RepoDir "last_url.txt"
Set-Content -Path $urlLogPath -Value $viewUrl -Encoding UTF8

# Ensure QR output directory exists
$qrDir = Split-Path -Parent $QrOutPath
if ($qrDir -and (-not (Test-Path $qrDir))) {
    New-Item -ItemType Directory -Path $qrDir -Force | Out-Null
}

# Generate crisp 300 DPI QR code PNG
# Priority 1: api.qrserver.com (zero installs required)
# Priority 2: local python qrcode fallback if offline
$qrDone = $false
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $encoded = [System.Uri]::EscapeDataString($viewUrl)
    $qrApiUrl = "https://api.qrserver.com/v1/create-qr-code/?size=420x420&margin=12&ecc=M&data=$encoded"
    Invoke-WebRequest -Uri $qrApiUrl -OutFile $QrOutPath -UseBasicParsing -TimeoutSec 20
    if ((Test-Path $QrOutPath) -and ((Get-Item $QrOutPath).Length -gt 200)) {
        $qrDone = $true
    }
} catch {
    $qrDone = $false
}

if (-not $qrDone) {
    try {
        $pyCode = "import qrcode; img=qrcode.make(r'''$viewUrl'''); img.save(r'''$QrOutPath''')"
        python -c $pyCode
        if ((Test-Path $QrOutPath) -and ((Get-Item $QrOutPath).Length -gt 200)) {
            $qrDone = $true
        }
    } catch {
        $qrDone = $false
    }
}

# Optional auto-publish to GitHub Pages
if ($AutoPush) {
    $gitDir = Join-Path $RepoDir ".git"
    if (Test-Path $gitDir) {
        Push-Location $RepoDir
        try {
            git add "index.html" "models/$destModelName" "models/$ModelId.json"
            git commit -m "Add 3D model $ModelId ($Title)" | Out-Null
            git push | Out-Null
        } catch {
            Write-Warning "Git push failed: $_"
        } finally {
            Pop-Location
        }
    }
}

if (-not $qrDone) {
    Write-Error "QR code generate nahi hua. Internet check karein ya 'pip install qrcode pillow' run karein."
    exit 1
}

Write-Output "OK|$viewUrl"
exit 0
