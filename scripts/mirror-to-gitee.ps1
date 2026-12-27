<#
.SYNOPSIS
    Mirror one Windows release to Gitee: push code + tag, create Release,
    upload assets, and write the latest.json manifest on the `update` branch.

.DESCRIPTION
    Design notes (read lib/services/update_service.dart before changing this):

    1. GitHub stays the single source of truth. Gitee is a mirror. Any failure
       here must NOT fail the GitHub release (workflow sets continue-on-error).
    2. The client never calls the Gitee API: anonymous calls get
       `403 Rate Limit Exceeded`. It only reads `update/latest.json` via raw
       (anonymous, no quota) and downloads the Release asset directly
       (verified: anonymous 200).
    3. Therefore download_url must be the fixed asset form:
       https://gitee.com/<owner>/<repo>/releases/download/<tag>/release.zip
    4. Idempotent: an existing tag/Release/asset is reused; the manifest is
       always overwritten with the newest version.

    NOTE: keep this file ASCII-only. PowerShell 5.1 decodes scripts without a
    BOM as ANSI(GBK) on Chinese Windows, which corrupts non-ASCII comments and
    silently breaks the script (same trap as the updater helper).

    Environment variables:
      GITEE_TOKEN      required, Gitee private token with `projects` scope
      GITEE_REPO       optional, owner/repo, default RuizeSun/class_score
      COMMIT_MESSAGE   optional, used to read the version (first line `build: x`)
      DIST_DIR         optional, artifact directory, default ./dist
#>

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Write-Section([string]$text) {
    Write-Host ''
    Write-Host "=== $text ===" -ForegroundColor Cyan
}

function Write-Info([string]$text) {
    Write-Host "  $text"
}

# ---------- 1. Read and validate input ----------
$token = $env:GITEE_TOKEN
if ([string]::IsNullOrWhiteSpace($token)) {
    Write-Host 'GITEE_TOKEN is not configured, skipping Gitee mirror.' -ForegroundColor Yellow
    exit 0
}

$repo = $env:GITEE_REPO
if ([string]::IsNullOrWhiteSpace($repo)) { $repo = 'RuizeSun/class_score' }
$parts = $repo.Split('/')
if ($parts.Count -ne 2) {
    throw "GITEE_REPO must be owner/repo, got: $repo"
}
$owner = $parts[0]
$repoName = $parts[1]

$distDir = $env:DIST_DIR
if ([string]::IsNullOrWhiteSpace($distDir)) { $distDir = './dist' }

# Same rule as the Extract step in flutter.yml: first line `build: <version>`.
# RELEASE_VERSION overrides it so a mirror can be re-run for an already-built
# release (workflow_dispatch backfill) without a new `build:` commit.
$version = $env:RELEASE_VERSION
if (-not [string]::IsNullOrWhiteSpace($version)) { $version = $version.Trim() }
if ([string]::IsNullOrWhiteSpace($version)) {
    $commitMessage = $env:COMMIT_MESSAGE
    if ([string]::IsNullOrWhiteSpace($commitMessage)) { $commitMessage = '' }
    foreach ($line in ($commitMessage -split "`r?`n")) {
        if ($line -match '^build:\s*(\S+)') { $version = $Matches[1].Trim(); break }
    }
}
if ([string]::IsNullOrWhiteSpace($version)) {
    Write-Host 'Not a release commit (build: <version>), skipping Gitee mirror.' -ForegroundColor Yellow
    exit 0
}
$tag = $version

Write-Section "Gitee mirror $repo version $version"

# ---------- 1b. Release notes from CHANGELOG.md ----------
# Same source as the GitHub Release and the in-app update guide. Historical
# versions without a CHANGELOG section (backfill) fall back to the old text.
$changelogPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'CHANGELOG.md'
$notes = ''
try {
    $extractor = Join-Path $PSScriptRoot 'extract-release-notes.ps1'
    $notes = (& $extractor -Version $version -ChangelogPath $changelogPath -AllowMissing) -join "`n"
} catch {
    Write-Info "reading CHANGELOG failed (non-fatal): $($_.Exception.Message)"
}
$notes = $notes.Trim()
if ([string]::IsNullOrWhiteSpace($notes)) {
    $notes = "Automated release for version $version"
    Write-Info 'CHANGELOG.md has no section for this version, using fallback release notes'
} else {
    Write-Info ("release notes: {0} chars from CHANGELOG.md" -f $notes.Length)
}

# ---------- 2. Locate artifacts ----------
$zipPath = Join-Path $distDir 'release.zip'
$shaPath = Join-Path $distDir 'release.zip.sha256'
foreach ($f in @($zipPath, $shaPath)) {
    if (-not (Test-Path -LiteralPath $f)) { throw "Missing artifact: $f (did build-windows succeed?)" }
}
$zipSize = (Get-Item -LiteralPath $zipPath).Length
$shaValue = ((Get-Content -LiteralPath $shaPath -Raw) -replace '\s', '')
if ($shaValue -notmatch '^[0-9a-fA-F]{64}$') {
    throw "release.zip.sha256 is not a valid hash: $shaValue"
}
Write-Info ("artifact: release.zip {0:N0} bytes, sha256 {1}..." -f $zipSize, $shaValue.Substring(0, 12))
if ($zipSize -gt 100MB) {
    throw "release.zip is larger than the Gitee per-asset limit of 100MB"
}

# ---------- 3. Push code and tag ----------
Write-Section 'Push code and tag'
# Always push by URL rather than a remote name. The manifest step later runs in a
# brand-new repo in RUNNER_TEMP, where a remote named `gitee` does not exist --
# that broke 1.6.3 with "fatal: 'gitee' does not appear to be a git repository".
$remote = "https://oauth2:$token@gitee.com/$owner/$repoName.git"
# Push the tag after main: creating the Release needs the tag to exist.
git push --quiet $remote "HEAD:refs/heads/main"
if ($LASTEXITCODE -ne 0) { throw 'Failed to push main to Gitee (resolve divergence manually first)' }
Write-Info 'main synced'

# The tag may already exist (re-run), skip in that case.
# NOTE: use ${tag} not $tag here. In PowerShell `$tag:` parses the colon as part
# of the variable name, so "refs/tags/$tag:refs/tags/$tag" silently becomes
# "refs/tags//tags/1.6.2" and git fails with "invalid refspec" (hit on 1.6.2).
$remoteTags = git ls-remote --tags $remote "refs/tags/${tag}"
if ([string]::IsNullOrWhiteSpace(($remoteTags -join ''))) {
    # A backfill run (workflow_dispatch) starts from a fresh clone that has no
    # tag at all, and the commit may not even be on the checked-out branch.
    # Try the local tag first, then fetch it from GitHub by name.
    $localTag = git tag -l "${tag}"
    if ([string]::IsNullOrWhiteSpace(($localTag -join ''))) {
        Write-Info "tag $tag not in local clone, fetching from GitHub"
        git fetch --quiet origin "refs/tags/${tag}:refs/tags/${tag}"
        if ($LASTEXITCODE -ne 0) {
            throw "Tag $tag not found locally nor on GitHub; cannot mirror (check the version number)"
        }
    }
    git push --quiet $remote "refs/tags/${tag}:refs/tags/${tag}"
    if ($LASTEXITCODE -ne 0) { throw "Failed to push tag $tag to Gitee" }
    Write-Info "tag $tag pushed"
} else {
    Write-Info "tag $tag already exists, skip"
}

# ---------- 4. Create Release (reuse when it exists) ----------
Write-Section 'Create Gitee Release'
$apiBase = "https://gitee.com/api/v5/repos/$owner/$repoName"
$headers = @{ 'Content-Type' = 'application/json;charset=UTF-8' }

# access_token goes in the query string, not the JSON body: the docs define it
# as a query/form parameter, and a token smuggled into a JSON body is not
# reliably parsed. Probed and confirmed both query and Authorization header are
# recognised by Gitee (invalid values return 401 rather than being ignored).
$releaseBody = @{
    tag_name         = $tag
    name             = "Release $version"
    body             = $notes
    target_commitish = 'main'
} | ConvertTo-Json -Compress

try {
    $release = Invoke-RestMethod -Method Post -Uri "$apiBase/releases?access_token=$token" -Headers $headers -Body $releaseBody
} catch {
    $detail = $_.ErrorDetails.Message
    # Distinguish "already exists" (expected on re-runs) from real failures such
    # as a bad token. Without this, an invalid token merely reports "not found"
    # and hides the actual cause.
    if ($detail -match '401|Unauthorized|token') {
        throw "Gitee rejected the token (check GITEE_TOKEN has the projects scope): $detail"
    }
    Write-Info "Create Release failed (probably exists): $detail"
    $existing = Invoke-RestMethod -Uri "$apiBase/releases?access_token=$token&per_page=50"
    $release = $existing | Where-Object {
        $_.PSObject.Properties['tag_name'] -and $_.tag_name -eq $tag
    } | Select-Object -First 1
    if ($null -eq $release) { throw "Release $tag not created and not found: $detail" }
    Write-Info "reusing Release id=$($release.id)"
}
$releaseId = $null
if ($release.PSObject.Properties['id']) { $releaseId = $release.id }
if ($null -eq $releaseId) { throw 'Gitee returned a Release without an id' }
Write-Info "Release id=$releaseId"

# Keep the Release description in sync with CHANGELOG.md even when reusing an
# existing Release (workflow_dispatch backfill of an older version).
try {
    $patchBody = @{
        name = "Release $version"
        body = $notes
    } | ConvertTo-Json -Compress
    Invoke-RestMethod -Method Patch -Uri "$apiBase/releases/$releaseId?access_token=$token" -Headers $headers -Body $patchBody | Out-Null
    Write-Info 'Release notes synced'
} catch {
    Write-Info "updating Release notes failed (non-fatal): $($_.Exception.Message)"
}

# ---------- 5. Upload assets (skip when present) ----------
Write-Section 'Upload Release assets'
$existingAttach = @()
try {
    $existingAttach = @(Invoke-RestMethod -Uri "$apiBase/releases/$releaseId/attach_files?access_token=$token")
} catch {
    Write-Info "reading existing assets failed (treat as none): $($_.Exception.Message)"
}
# Property access must be defensive: under Set-StrictMode -Version Latest,
# touching a missing property throws instead of yielding $null.
$existingNames = @(
    $existingAttach | ForEach-Object {
        if ($_.PSObject.Properties['name']) { $_.name }
    }
)

foreach ($file in @($zipPath, $shaPath)) {
    $name = Split-Path -Leaf $file
    if ($existingNames -contains $name) {
        Write-Info "$name exists, skip upload"
        continue
    }
    # multipart/form-data via curl.exe: hand-rolling boundaries in PS 5.1 is fragile
    $uploadUrl = "$apiBase/releases/$releaseId/attach_files?access_token=$token"
    # 2026-12-22 1.7.10：上传 13.8MB 的 release.zip 时 Gitee 侧连接被重置（curl 55），
    # 一次失败就 throw 会让整个镜像标红、latest.json 停在旧版本。这里退避重试；
    # 每次失败后先回查附件列表——连接重置时服务端可能其实已经收完，避免重复上传。
    $uploaded = $false
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        & curl.exe -sS -f -X POST $uploadUrl -F "file=@$file" | Out-Null
        if ($LASTEXITCODE -eq 0) { $uploaded = $true; break }
        Write-Info "$name upload attempt $attempt failed (curl exit $LASTEXITCODE)"
        if ($attempt -ge 4) { break }
        Start-Sleep -Seconds (5 * $attempt)
        try {
            $after = @(Invoke-RestMethod -Uri "$apiBase/releases/$releaseId/attach_files?access_token=$token")
            $afterNames = @(
                $after | ForEach-Object {
                    if ($_.PSObject.Properties['name']) { $_.name }
                }
            )
            if ($afterNames -contains $name) {
                Write-Info "$name already present after failed response, treat as uploaded"
                $uploaded = $true
                break
            }
        } catch {
            Write-Info "recheck assets failed: $($_.Exception.Message)"
        }
    }
    if (-not $uploaded) { throw "Failed to upload $name to Gitee" }
    Write-Info "$name uploaded"
}

# ---------- 6. Write latest.json on the update branch (client entry point) ----------
Write-Section 'Write latest.json manifest'
$downloadUrl = "https://gitee.com/$owner/$repoName/releases/download/$tag/release.zip"
$manifest = [ordered]@{
    version      = $version
    tag          = $tag
    notes        = $notes
    download_url = $downloadUrl
    sha256       = $shaValue.ToLower()
    size         = $zipSize
    published_at = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}
$manifestJson = $manifest | ConvertTo-Json -Depth 3
Write-Info "download_url: $downloadUrl"

# Orphan branch so main history stays clean.
$work = Join-Path $env:RUNNER_TEMP 'gitee-manifest'
if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
New-Item -ItemType Directory -Path $work -Force | Out-Null

Push-Location $work
try {
    git init --quiet --initial-branch=update
    git config user.name 'github-actions[bot]'
    git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
    # UTF-8 without BOM: jsonDecode on the client rejects a BOM prefix.
    [System.IO.File]::WriteAllText(
        (Join-Path $work 'latest.json'),
        $manifestJson,
        (New-Object System.Text.UTF8Encoding($false))
    )
    git add latest.json
    git commit --quiet -m "chore(update): latest.json for $version"
    # Push by full URL, not the `gitee` remote name: this is a freshly-initialised
    # repo in RUNNER_TEMP and remote names added in the checkout are not inherited.
    # Using the name here failed with "fatal: 'gitee' does not appear to be a git
    # repository" on 1.6.3.
    git push --quiet --force $remote 'HEAD:refs/heads/update'
    if ($LASTEXITCODE -ne 0) { throw 'Failed to push update branch to Gitee' }
} finally {
    Pop-Location
}
Write-Info 'update branch updated'

# ---------- 7. Anonymous verification ----------
Write-Section 'Verify manifest and asset anonymously'
try {
    $rawUrl = "https://gitee.com/$owner/$repoName/raw/update/latest.json"
    $manifestCheck = Invoke-RestMethod -Uri $rawUrl -TimeoutSec 30
    $remoteVersion = $null
    if ($manifestCheck.PSObject.Properties['version']) { $remoteVersion = $manifestCheck.version }
    if ($remoteVersion -ne $version) {
        throw "manifest version mismatch: expected $version, got $remoteVersion"
    }
    Write-Info "manifest readable anonymously: version=$remoteVersion"

    $head = Invoke-WebRequest -Uri $downloadUrl -Method Head -UseBasicParsing -TimeoutSec 30
    Write-Info "asset reachable anonymously: HTTP $($head.StatusCode)"
} catch {
    # Verification failure must not fail the release (raw may still cache 60s).
    Write-Host "  verification failed: $($_.Exception.Message)" -ForegroundColor Yellow
}

Write-Host ''
Write-Host "Gitee mirror done: $repo $version" -ForegroundColor Green
