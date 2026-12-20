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
    [Parameter(Mandatory = $false)][string]$PartIndex = "",
    [Parameter(Mandatory = $false)][string]$MatchKey = "",
    [Parameter(Mandatory = $false)][string]$FlatFile = "",
    [Parameter(Mandatory = $false)][string]$ThicknessMm = "",
    [Parameter(Mandatory = $false)][string]$Bends = "",
    [Parameter(Mandatory = $false)][string]$BendSummary = "",
    [Parameter(Mandatory = $false)][string]$HoleCount = "",
    [Parameter(Mandatory = $false)][string]$HoleDetails = "",
    [Parameter(Mandatory = $false)][string]$SlotCount = "",
    [Parameter(Mandatory = $false)][switch]$RegisterPartOnly,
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

function Save-QrPng([string]$url, [string]$outPath) {
    $qrDir = Split-Path -Parent $outPath
    if ($qrDir -and (-not (Test-Path $qrDir))) {
        New-Item -ItemType Directory -Path $qrDir -Force | Out-Null
    }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $encoded = [System.Uri]::EscapeDataString($url)
    $done = $false

    if (-not $done) {
        try {
            Invoke-WebRequest -Uri "https://api.qrserver.com/v1/create-qr-code/?size=420x420&margin=10&ecc=M&data=$encoded" -OutFile $outPath -UseBasicParsing -TimeoutSec 20
            if ((Test-Path $outPath) -and ((Get-Item $outPath).Length -gt 200)) { $done = $true; Write-Log "QR OK via qrserver" }
        } catch { Write-Log "qrserver failed: $($_.Exception.Message)" }
    }
    if (-not $done) {
        try {
            Invoke-WebRequest -Uri "https://quickchart.io/qr?size=420&margin=2&ecLevel=M&text=$encoded" -OutFile $outPath -UseBasicParsing -TimeoutSec 20
            if ((Test-Path $outPath) -and ((Get-Item $outPath).Length -gt 200)) { $done = $true; Write-Log "QR OK via quickchart" }
        } catch { Write-Log "quickchart failed: $($_.Exception.Message)" }
    }
    if (-not $done) {
        try {
            if (Get-Command python -ErrorAction SilentlyContinue) {
                $pyCode = "import qrcode; img=qrcode.make(r'''$url'''); img.save(r'''$outPath''')"
                python -c $pyCode
                if ((Test-Path $outPath) -and ((Get-Item $outPath).Length -gt 200)) { $done = $true; Write-Log "QR OK via python" }
            }
        } catch { Write-Log "python qr failed: $($_.Exception.Message)" }
    }
    return $done
}

function Invoke-GitPushAll([string]$repo, [string]$commitMsg) {
    $gitExe = Find-GitExe
    $gitDir = Join-Path $repo ".git"
    if (-not $gitExe) { Write-Log "SKIP git push: git not installed"; return $false }
    if (-not (Test-Path $gitDir)) { Write-Log "SKIP git push: .git folder missing"; return $false }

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

# --- Mode 1: Batch Push Only ---
if ($PushAllOnly) {
    Write-Log "--- Batch Git Push Start ---"
    $ok = Invoke-GitPushAll -repo $RepoDir -commitMsg "Publish 3D assembly, highlights & flats ($(Get-Date -Format 'dd-MM-yyyy HH:mm'))"
    if ($ok) { Write-Output "PUSH_OK"; exit 0 } else { exit 1 }
}

# --- Mode 2: Register Part Inside Assembly JSON + Generate Highlight QR (?m=assyId&p=partIdx) ---
if ($RegisterPartOnly) {
    if ([string]::IsNullOrWhiteSpace($ModelId) -or [string]::IsNullOrWhiteSpace($PartIndex)) {
        Write-Log "ERROR: RegisterPartOnly requires ModelId and PartIndex"
        exit 2
    }
    Write-Log "--- Register Part #$PartIndex ($Title | match=$MatchKey) into $ModelId ---"

    $metaPath = Join-Path $modelsDir "$ModelId.json"
    if (Test-Path $metaPath) {
        $metaObj = Get-Content -Path $metaPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } else {
        $metaObj = [PSCustomObject]@{ id = $ModelId; file = "$ModelId.glb"; title = $ModelId }
    }

    # Ensure .parts hashtable exists
    $partsHash = [ordered]@{}
    if ($metaObj.PSObject.Properties.Name -contains "parts" -and $metaObj.parts) {
        foreach ($prop in $metaObj.parts.PSObject.Properties) {
            $partsHash[$prop.Name] = $prop.Value
        }
    }

    # Copy optional unfolded flat 3D GLB file
    $flatFileName = ""
    if (-not [string]::IsNullOrWhiteSpace($FlatFile) -and (Test-Path $FlatFile)) {
        $fExt = [System.IO.Path]::GetExtension($FlatFile).ToLower()
        if ([string]::IsNullOrEmpty($fExt)) { $fExt = ".glb" }
        $flatFileName = "${ModelId}_f${PartIndex}${fExt}"
        Copy-Item -Path $FlatFile -Destination (Join-Path $modelsDir $flatFileName) -Force
        Write-Log "Saved flat 3D: $flatFileName ($((Get-Item (Join-Path $modelsDir $flatFileName)).Length) bytes)"
    }

    $partsHash[$PartIndex] = [ordered]@{
        name        = $Title
        match       = $MatchKey
        flatFile    = $flatFileName
        flatSize    = $SizeText
        weightKg    = $WeightKg
        thicknessMm = $ThicknessMm
        bends       = $Bends
        bendSummary = $BendSummary
        holeCount   = $HoleCount
        holeDetails = $HoleDetails
        slotCount   = $SlotCount
    }

    # Rebuild ordered metadata cleanly (PowerShell 5.1 safe!)
    $outMeta = [ordered]@{}
    foreach ($prop in $metaObj.PSObject.Properties) {
        if ($prop.Name -ne "parts") { $outMeta[$prop.Name] = $prop.Value }
    }
    $outMeta["parts"] = $partsHash
    $outMeta | ConvertTo-Json -Depth 6 | Set-Content -Path $metaPath -Encoding UTF8

    $cleanBase = $BaseUrl.Trim().TrimEnd("/")
    $partUrl = "$cleanBase/?m=$ModelId&p=$PartIndex"
    if (Save-QrPng -url $partUrl -outPath $QrOutPath) {
        Write-Output "OK|$partUrl"
        exit 0
    } else {
        exit 1
    }
}

# --- Mode 3: Publish Full Assembly / Standalone Part ---
if ([string]::IsNullOrWhiteSpace($ModelFile) -or [string]::IsNullOrWhiteSpace($ModelId)) {
    Write-Log "ERROR: ModelFile and ModelId are required."
    exit 2
}
Write-Log "--- QR Publish ($ModelId | $Title) ---"

if (-not (Test-Path $ModelFile)) {
    Write-Log "ERROR: ModelFile not found: $ModelFile"
    exit 2
}

$ext = [System.IO.Path]::GetExtension($ModelFile).ToLower()
if ([string]::IsNullOrEmpty($ext)) { $ext = ".glb" }
$destModelName = "$ModelId$ext"
Copy-Item -Path $ModelFile -Destination (Join-Path $modelsDir $destModelName) -Force
Write-Log "Saved $destModelName ($((Get-Item (Join-Path $modelsDir $destModelName)).Length) bytes)"

$pinHash = ""
if (-not [string]::IsNullOrWhiteSpace($Pin)) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $pinHash = (($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Pin.Trim()))) | ForEach-Object { $_.ToString("x2") }) -join ""
    $sha.Dispose()
}

$meta = [ordered]@{
    id       = $ModelId
    file     = $destModelName
    title    = $Title
    client   = $Client
    size     = $SizeText
    weightKg = $WeightKg
    partOf   = $PartOf
    date     = (Get-Date -Format "dd-MM-yyyy")
    parts    = [ordered]@{}
}
if ($pinHash -ne "") { $meta["pinHash"] = $pinHash }
$meta | ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path $modelsDir "$ModelId.json") -Encoding UTF8

$cleanBase = $BaseUrl.Trim().TrimEnd("/")
$viewUrl = "$cleanBase/?m=$ModelId"
if ([string]::IsNullOrWhiteSpace($PartOf)) {
    Set-Content -Path (Join-Path $RepoDir "last_url.txt") -Value $viewUrl -Encoding UTF8
}

$qrDone = Save-QrPng -url $viewUrl -outPath $QrOutPath
if ($qrDone -and [string]::IsNullOrWhiteSpace($PartOf)) {
    try { Copy-Item -Path $QrOutPath -Destination (Join-Path $RepoDir "last_qr.png") -Force } catch {}
}

if ($AutoPush -and (-not $SkipPush)) {
    Invoke-GitPushAll -repo $RepoDir -commitMsg "Add 3D model $ModelId ($Title)" | Out-Null
}

if (-not $qrDone) { Write-Log "ERROR: All QR generators failed!"; exit 1 }
Write-Output "OK|$viewUrl"
exit 0
