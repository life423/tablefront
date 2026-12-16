param()
$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$documents = @('README.md', 'RELEASE_NOTES.md', 'Docs/GAME_GUIDE.md')
$results = [Collections.Generic.List[object]]::new()
$downloads = @{}

function RecordCheck([string]$Document, [string]$Name, [scriptblock]$Check) {
    try {
        & $Check | Out-Null
        $results.Add([pscustomobject]@{ document = $Document; name = $Name; passed = $true })
    } catch {
        $results.Add([pscustomobject]@{ document = $Document; name = $Name; passed = $false; error = $_.Exception.Message })
    }
}

function WithoutCode([string]$Text) {
    # Keep line breaks for readable checks, but ignore examples inside fenced code blocks.
    $lines = [Collections.Generic.List[string]]::new()
    $fence = $null
    foreach ($line in ($Text -split '\r?\n')) {
        if (!$fence -and $line -match '^\s{0,3}(`{3,}|~{3,})') {
            $fence = $Matches[1]
            $lines.Add('')
        } elseif ($fence) {
            if ($line -match ('^\s{0,3}' + [regex]::Escape($fence[0].ToString()) + '{' + $fence.Length + ',}\s*$')) { $fence = $null }
            $lines.Add('')
        } else {
            $lines.Add($line)
        }
    }
    return $lines -join "`n"
}

function MarkdownAnchors([string]$Text) {
    $anchors = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $duplicates = @{}
    foreach ($heading in [regex]::Matches((WithoutCode $Text), '(?m)^\s{0,3}#{1,6}\s+(.+?)\s*#*\s*$')) {
        $label = $heading.Groups[1].Value
        $label = [regex]::Replace($label, '!?(\[([^\]]+)\])\([^)]*\)', '$2')
        $label = [regex]::Replace($label, '<[^>]*>', '')
        $slug = [Net.WebUtility]::HtmlDecode($label).ToLowerInvariant()
        $slug = [regex]::Replace($slug, '[^\p{L}\p{M}\p{N}_\-\s]', '')
        $slug = [regex]::Replace($slug, '\s', '-')
        if ($duplicates.ContainsKey($slug)) {
            $duplicates[$slug]++
            [void]$anchors.Add($slug + '-' + $duplicates[$slug])
        } else {
            $duplicates[$slug] = 0
            [void]$anchors.Add($slug)
        }
    }
    return ,$anchors
}

foreach ($document in $documents) {
    $path = Join-Path $repoRoot $document
    RecordCheck $document 'document exists' { if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing $document" } }
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { continue }
    $text = WithoutCode ([IO.File]::ReadAllText($path))
    RecordCheck $document 'one document title' {
        if ([regex]::Matches($text, '(?m)^\s{0,3}#\s+\S').Count -ne 1) { throw 'Use exactly one H1 document title.' }
    }
    $documentDownloads = [regex]::Matches($text, 'https://github\.com/life423/tablefront/releases/download/[^\s)<>]+')
    $downloads[$document] = @($documentDownloads | ForEach-Object { $_.Value })
    RecordCheck $document 'one clear Windows installer download' {
        $required = if ($document -eq 'Docs/GAME_GUIDE.md') { 0 } else { 1 }
        if ($documentDownloads.Count -gt 1 -or $documentDownloads.Count -lt $required) { throw 'README and release notes need one installer link; the field guide may have at most one.' }
        foreach ($download in $documentDownloads) {
            if ($download.Value -cnotmatch '^https://github\.com/life423/tablefront/releases/download/[A-Za-z0-9][A-Za-z0-9._-]*/Tablefront-Setup-v\d+\.\d+\.\d+(\.\d+)?\.exe$') {
                throw "Unexpected installer download: $($download.Value)"
            }
        }
    }
    # These reading documents use inline Markdown links/images. Check local files and
    # Markdown heading anchors without making unreliable external network requests.
    $links = [regex]::Matches($text, '!?\[[^\]\r\n]*\]\((?<target><[^>\r\n]+>|[^\s)]+)(?:\s+"[^"\r\n]*")?\)')
    foreach ($link in $links) {
        $target = $link.Groups['target'].Value.Trim('<', '>')
        if ($target -match '^https://') { continue }
        RecordCheck $document ("local link $target") {
            if ($target -match '^[A-Za-z][A-Za-z0-9+.-]*:') { throw 'Use HTTPS for web links and relative paths for repository files.' }
            $parts = $target -split '#', 2
            $relativePath = [Uri]::UnescapeDataString(($parts[0] -split '\?', 2)[0])
            $destination = if (!$relativePath) { $path } else { [IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetDirectoryName($path)) $relativePath)) }
            if (!$destination.StartsWith($repoRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw 'Link leaves the repository.' }
            if (!(Test-Path -LiteralPath $destination -PathType Leaf)) { throw "Link target does not exist: $target" }
            if ($parts.Length -eq 2 -and $parts[1] -and [IO.Path]::GetExtension($destination) -eq '.md') {
                $fragment = [Uri]::UnescapeDataString($parts[1])
                if (!(MarkdownAnchors ([IO.File]::ReadAllText($destination))).Contains($fragment)) { throw "Markdown heading does not exist: $target" }
            }
        }
    }
}

RecordCheck 'README.md / RELEASE_NOTES.md / Docs/GAME_GUIDE.md' 'download links agree' {
    $expected = @($downloads['README.md'])
    if ($expected.Count -ne 1) { throw 'README needs exactly one installer link before links can be compared.' }
    foreach ($document in @('RELEASE_NOTES.md', 'Docs/GAME_GUIDE.md')) {
        foreach ($download in @($downloads[$document])) {
            if ($download -cne $expected[0]) { throw "$document points to a different Windows installer." }
        }
    }
}

$resultDirectory = Join-Path $repoRoot 'TestResults'
New-Item -ItemType Directory -Path $resultDirectory -Force | Out-Null
$reportPath = Join-Path $resultDirectory 'reading-markdown-tests.json'
$failed = @($results | Where-Object { !$_.passed }).Count
$report = [ordered]@{
    suite = 'Tablefront reading Markdown'
    completedUtc = [DateTime]::UtcNow.ToString('o')
    passed = $results.Count - $failed
    failed = $failed
    tests = @($results.ToArray())
    scope = 'Document H1s, inline relative file links and Markdown heading anchors, plus matching installer downloads. External URLs are not fetched; reference-style links and HTML anchors are not checked.'
}
[IO.File]::WriteAllText($reportPath, ($report | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
if ($failed -ne 0) {
    $results | Where-Object { !$_.passed } | ForEach-Object { Write-Output ("FAIL {0}: {1}: {2}" -f $_.document, $_.name, $_.error) }
    throw "$failed reading Markdown checks failed. See $reportPath"
}
Write-Output "$($report.passed) reading Markdown checks passed. See $reportPath"
