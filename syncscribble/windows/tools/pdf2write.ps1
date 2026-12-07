$ErrorActionPreference = 'Stop'

$foreground = $false
$compress = $true
$vector = $false
$pdfIn = ''
$outFile = ''

for ($i = 0; $i -lt $args.Count; $i++) {
    $key = [string]$args[$i]
    switch -Exact ($key) {
        '-f'           { $foreground = $true }
        '--fg'         { $foreground = $true }
        '--foreground' { $foreground = $true }
        '--nozip'      { $compress = $false }
        '--vector'     { $vector = $true }
        '-o' {
            if ($i + 1 -ge $args.Count) { [Console]::Error.WriteLine('Missing argument after -o'); exit 1 }
            $i++; $outFile = [string]$args[$i]
        }
        '--output' {
            if ($i + 1 -ge $args.Count) { [Console]::Error.WriteLine('Missing argument after --output'); exit 1 }
            $i++; $outFile = [string]$args[$i]
        }
        default { $pdfIn = $key }
    }
}

if ([string]::IsNullOrWhiteSpace($pdfIn)) {
    Write-Output 'pdf2write: Convert PDF to svg document for Stylus Labs Write'
    Write-Output 'Usage: pdf2write [options] <PDF-file>'
    Write-Output '  -f,--fg,--foreground: place page images in editable layer instead of ruling layer'
    Write-Output '  -o,--output FILE:     specify output filename/path (default: <input>.svgz)'
    Write-Output '  --nozip:              generate uncompressed svg instead of svgz'
    Write-Output '  --vector:             convert to vectors instead of images (-f does not apply)'
    exit 1
}

function Find-PopplerExe([string]$ExeName) {
    $candidates = @(
        (Join-Path $PSScriptRoot $ExeName),
        (Join-Path $PSScriptRoot "poppler\Library\bin\$ExeName"),
        (Join-Path $PSScriptRoot "poppler\bin\$ExeName")
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    $cmd = Get-Command $ExeName -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    $wingetRoot = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Path -LiteralPath $wingetRoot) {
        $pkgs = Get-ChildItem -LiteralPath $wingetRoot -Filter 'oschwartz10612.Poppler*' -Directory -ErrorAction SilentlyContinue
        foreach ($pkg in $pkgs) {
            $hit = Get-ChildItem -LiteralPath $pkg.FullName -Filter $ExeName -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($hit) { return $hit.FullName }
        }
    }
    return $null
}

function Format-WinArg([string]$Arg) {
    if ($null -eq $Arg) { return '""' }
    if ($Arg.Length -gt 0 -and $Arg -notmatch '[\s"]') { return $Arg }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $bs = 0
    for ($i = 0; $i -lt $Arg.Length; $i++) {
        $ch = $Arg[$i]
        if ($ch -eq '\') {
            $bs++
        } elseif ($ch -eq '"') {
            if ($bs -gt 0) { [void]$sb.Append('\', $bs * 2) }
            $bs = 0
            [void]$sb.Append('\"')
        } else {
            if ($bs -gt 0) { [void]$sb.Append('\', $bs) }
            $bs = 0
            [void]$sb.Append($ch)
        }
    }
    if ($bs -gt 0) { [void]$sb.Append('\', $bs * 2) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Invoke-NativeTool([string]$ExePath, [string[]]$ArgList) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ExePath
    $psi.Arguments = (($ArgList | ForEach-Object { Format-WinArg $_ }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    [void]$proc.Start()
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()
    $proc.WaitForExit()
    [System.Threading.Tasks.Task]::WaitAll(@($outTask, $errTask))

    return [PSCustomObject]@{
        ExitCode = $proc.ExitCode
        StdOut   = $outTask.Result
        StdErr   = $errTask.Result
    }
}

function Format-ShortErr([string]$ErrText) {
    if ([string]::IsNullOrWhiteSpace($ErrText)) { return '' }
    $trimmed = $ErrText.Trim()
    if ($trimmed.Length -gt 1200) {
        return $trimmed.Substring(0, 1200) + '...'
    }
    return $trimmed
}

function Ensure-MaskHelper {
    if (-not ('Pdf2WriteSvgMaskHelper' -as [type])) {
        Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;

public static class Pdf2WriteSvgMaskHelper
{
    public static string MergeImageAndMask(string rgbB64, string maskB64)
    {
        byte[] rgbRawBytes = Convert.FromBase64String(rgbB64);
        byte[] maskRawBytes = Convert.FromBase64String(maskB64);

        using (var rgbMs = new MemoryStream(rgbRawBytes))
        using (var maskMs = new MemoryStream(maskRawBytes))
        using (var rgbOrig = new Bitmap(rgbMs))
        using (var maskOrig = new Bitmap(maskMs))
        {
            int w = rgbOrig.Width;
            int h = rgbOrig.Height;
            if (w <= 0 || h <= 0) return "";

            using (var rgb = new Bitmap(w, h, PixelFormat.Format32bppArgb))
            using (var mask = new Bitmap(w, h, PixelFormat.Format32bppArgb))
            {
                using (var g = Graphics.FromImage(rgb))
                {
                    g.CompositingMode = CompositingMode.SourceCopy;
                    g.InterpolationMode = InterpolationMode.NearestNeighbor;
                    g.DrawImage(rgbOrig, new Rectangle(0, 0, w, h), new Rectangle(0, 0, rgbOrig.Width, rgbOrig.Height), GraphicsUnit.Pixel);
                }
                using (var g = Graphics.FromImage(mask))
                {
                    g.CompositingMode = CompositingMode.SourceCopy;
                    g.InterpolationMode = (maskOrig.Width == w && maskOrig.Height == h) ? InterpolationMode.NearestNeighbor : InterpolationMode.Bilinear;
                    g.PixelOffsetMode = PixelOffsetMode.Half;
                    g.DrawImage(maskOrig, new Rectangle(0, 0, w, h), new Rectangle(0, 0, maskOrig.Width, maskOrig.Height), GraphicsUnit.Pixel);
                }

                var rect = new Rectangle(0, 0, w, h);
                var rgbData = rgb.LockBits(rect, ImageLockMode.ReadWrite, PixelFormat.Format32bppArgb);
                var maskData = mask.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);

                int stride = rgbData.Stride;
                int mStride = maskData.Stride;
                int totalBytes = stride * h;
                byte[] rgbBuf = new byte[totalBytes];
                byte[] maskBuf = new byte[mStride * h];

                Marshal.Copy(rgbData.Scan0, rgbBuf, 0, rgbBuf.Length);
                Marshal.Copy(maskData.Scan0, maskBuf, 0, maskBuf.Length);
                mask.UnlockBits(maskData);

                int maxA = 0;
                int minA = 255;

                for (int y = 0; y < h; y++)
                {
                    int rRow = y * stride;
                    int mRow = y * mStride;
                    for (int x = 0; x < w; x++)
                    {
                        int ri = rRow + x * 4;
                        int mi = mRow + x * 4;
                        byte mB = maskBuf[mi];
                        byte mG = maskBuf[mi + 1];
                        byte mR = maskBuf[mi + 2];
                        byte mA = maskBuf[mi + 3];
                        byte sA = rgbBuf[ri + 3];

                        double lum = (0.2126 * mR + 0.7152 * mG + 0.0722 * mB) * (mA / 255.0);
                        int outA = (int)Math.Round((sA / 255.0) * lum);
                        if (outA < 0) outA = 0;
                        if (outA > 255) outA = 255;

                        if (outA > maxA) maxA = outA;
                        if (outA < minA) minA = outA;

                        if (outA == 0)
                        {
                            rgbBuf[ri] = 0;
                            rgbBuf[ri + 1] = 0;
                            rgbBuf[ri + 2] = 0;
                            rgbBuf[ri + 3] = 0;
                        }
                        else
                        {
                            rgbBuf[ri + 3] = (byte)outA;
                        }
                    }
                }

                if (maxA == 0)
                {
                    rgb.UnlockBits(rgbData);
                    return "";
                }
                if (minA == 255)
                {
                    rgb.UnlockBits(rgbData);
                    return "OPAQUE";
                }

                Marshal.Copy(rgbBuf, 0, rgbData.Scan0, rgbBuf.Length);
                rgb.UnlockBits(rgbData);

                using (var outMs = new MemoryStream())
                {
                    rgb.Save(outMs, ImageFormat.Png);
                    return Convert.ToBase64String(outMs.ToArray());
                }
            }
        }
    }
}
'@
    }
}

function Resolve-CairoSvgMasks([string]$SvgText) {
    if ($SvgText -notmatch '<mask\b') {
        return $SvgText
    }

    Ensure-MaskHelper

    # Collect embedded <image id="..." ... xlink:href="data:image/...;base64,..."/> definitions
    $images = @{}
    $imgMatches = [regex]::Matches($SvgText, '<image\b([^>]*?)/>')
    foreach ($im in $imgMatches) {
        $attrs = $im.Groups[1].Value
        $idM = [regex]::Match($attrs, '\bid="([^"]+)"')
        $hrefM = [regex]::Match($attrs, '\bxlink:href="data:image/(?:png|jpeg);base64,([^"]+)"')
        if ($idM.Success -and $hrefM.Success) {
            $wM = [regex]::Match($attrs, '\bwidth="([^"]+)"')
            $hM = [regex]::Match($attrs, '\bheight="([^"]+)"')
            $images[$idM.Groups[1].Value] = @{
                B64    = $hrefM.Groups[1].Value
                Width  = if ($wM.Success) { $wM.Groups[1].Value } else { '' }
                Height = if ($hM.Success) { $hM.Groups[1].Value } else { '' }
            }
        }
    }

    # Parse <mask id="..."> blocks generated by pdftocairo
    $imgMasks = @{}
    $opacityMasks = @{}
    $resolvedMaskIds = New-Object 'System.Collections.Generic.HashSet[string]'
    $maskMatches = [regex]::Matches($SvgText, '<mask\b[^>]*\bid="([^"]+)"[^>]*>([\s\S]*?)</mask>')
    foreach ($mm in $maskMatches) {
        $maskId = $mm.Groups[1].Value
        $body = $mm.Groups[2].Value
        $useM = [regex]::Match($body, '<use\b[^>]*\bxlink:href="#([^"]+)"')
        if ($useM.Success -and $images.ContainsKey($useM.Groups[1].Value)) {
            $imgMasks[$maskId] = $useM.Groups[1].Value
            [void]$resolvedMaskIds.Add($maskId)
        } elseif ($body -match 'fill-opacity="([0-9.]+)"') {
            $opacityMasks[$maskId] = $matches[1]
            [void]$resolvedMaskIds.Add($maskId)
        }
    }

    if ($resolvedMaskIds.Count -eq 0) {
        return $SvgText
    }

    $mergedCache = @{}
    $newImageDefs = New-Object System.Text.StringBuilder

    # 1. Replace <g mask="url(#mask-K)"><use xlink:href="#source-N" .../></g> image-mask wrappers
    $SvgText = [regex]::Replace($SvgText, '<g\b[^>]*\bmask="url\(#([^"]+)\)"[^>]*>\s*(<use\b[^>]*/>)\s*</g>', {
        param($m)
        $maskId = $m.Groups[1].Value
        $useTag = $m.Groups[2].Value

        if ($opacityMasks.ContainsKey($maskId)) {
            $op = $opacityMasks[$maskId]
            return "<g opacity=`"$op`">`n$useTag`n</g>"
        }
        if (-not $imgMasks.ContainsKey($maskId)) {
            return $m.Value
        }

        $useHrefM = [regex]::Match($useTag, '\bxlink:href="#([^"]+)"')
        if (-not $useHrefM.Success) {
            return $m.Value
        }
        $rgbId = $useHrefM.Groups[1].Value
        if (-not $images.ContainsKey($rgbId)) {
            return $m.Value
        }

        $maskImgId = $imgMasks[$maskId]
        $cacheKey = "$rgbId|$maskImgId"
        if (-not $mergedCache.ContainsKey($cacheKey)) {
            $result = [Pdf2WriteSvgMaskHelper]::MergeImageAndMask($images[$rgbId].B64, $images[$maskImgId].B64)
            if ($result -eq '' -or $result -eq 'OPAQUE') {
                $mergedCache[$cacheKey] = $result
            } else {
                $newId = "${rgbId}_masked_${maskId}"
                $wAttr = if ($images[$rgbId].Width) { " width=`"$($images[$rgbId].Width)`"" } else { '' }
                $hAttr = if ($images[$rgbId].Height) { " height=`"$($images[$rgbId].Height)`"" } else { '' }
                [void]$newImageDefs.Append("<image id=`"$newId`" x=`"0`" y=`"0`"$wAttr$hAttr xlink:href=`"data:image/png;base64,$result`"/>`n")
                $mergedCache[$cacheKey] = $newId
            }
        }

        $cached = $mergedCache[$cacheKey]
        if ($cached -eq '') {
            return ''
        }
        if ($cached -eq 'OPAQUE') {
            return $useTag
        }
        return [regex]::Replace($useTag, '\bxlink:href="#[^"]+"', "xlink:href=`"#$cached`"")
    })

    # 2. Replace any remaining constant-opacity <g ... mask="url(#mask-K)" ...> opening tags
    if ($opacityMasks.Count -gt 0) {
        $SvgText = [regex]::Replace($SvgText, '<g\b([^>]*?)\bmask="url\(#([^"]+)\)"([^>]*)>', {
            param($m)
            $maskId = $m.Groups[2].Value
            if ($opacityMasks.ContainsKey($maskId)) {
                $op = $opacityMasks[$maskId]
                return "<g$($m.Groups[1].Value)opacity=`"$op`"$($m.Groups[3].Value)>"
            }
            return $m.Value
        })
    }

    # 3. Strip resolved <mask> definitions
    $SvgText = [regex]::Replace($SvgText, '<mask\b[^>]*\bid="([^"]+)"[^>]*>[\s\S]*?</mask>\s*', {
        param($m)
        if ($resolvedMaskIds.Contains($m.Groups[1].Value)) { return '' }
        return $m.Value
    })

    # 4. Insert newly merged RGBA <image> definitions inside </defs>
    if ($newImageDefs.Length -gt 0) {
        $defsBlock = $newImageDefs.ToString()
        $SvgText = [regex]::Replace($SvgText, '</defs>', { param($m) $defsBlock + '</defs>' }, 1)
    }

    # 5. Drop <image> definitions no longer referenced anywhere by xlink:href="#id"
    $usedIds = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($rm in [regex]::Matches($SvgText, '\bxlink:href="#([^"]+)"')) {
        [void]$usedIds.Add($rm.Groups[1].Value)
    }
    $SvgText = [regex]::Replace($SvgText, '<image\b[^>]*\bid="([^"]+)"[^>]*/>\s*', {
        param($m)
        if (-not $usedIds.Contains($m.Groups[1].Value)) { return '' }
        return $m.Value
    })

    return $SvgText
}

$cwd = (Get-Location).Path
$inFull = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($cwd, $pdfIn))
if (-not (Test-Path -LiteralPath $inFull)) {
    [Console]::Error.WriteLine("Input PDF not found: $inFull")
    exit 1
}

if ([string]::IsNullOrWhiteSpace($outFile)) {
    $baseOut = Join-Path (Get-Location).Path ([System.IO.Path]::GetFileNameWithoutExtension($inFull) + '.svg')
} else {
    $trimmed = $outFile -replace '\.svgz$', '' -replace '\.svg$', ''
    $baseOut = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($cwd, $trimmed + '.svg'))
}
$finalOut = if ($compress) { $baseOut + 'z' } else { $baseOut }

$outDir = [System.IO.Path]::GetDirectoryName($finalOut)
if ($outDir -and -not (Test-Path -LiteralPath $outDir)) {
    [System.IO.Directory]::CreateDirectory($outDir) | Out-Null
}

$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("pdf2write_" + [System.Guid]::NewGuid().ToString('N'))
[System.IO.Directory]::CreateDirectory($tempDir) | Out-Null

try {
    if ($vector) {
        $pdftocairo = Find-PopplerExe 'pdftocairo.exe'
        if (-not $pdftocairo) {
            [Console]::Error.WriteLine('Poppler (pdftocairo.exe) not found. Install it with: winget install oschwartz10612.Poppler')
            exit 1
        }

        $totalPages = $null
        $pdfinfo = Find-PopplerExe 'pdfinfo.exe'
        if ($pdfinfo) {
            $infoRes = Invoke-NativeTool $pdfinfo @($inFull)
            if ($infoRes.ExitCode -eq 0 -and $infoRes.StdOut -match '(?m)^Pages:\s+(\d+)') {
                $totalPages = [int]$matches[1]
            }
        }

        $maxPages = if ($totalPages -and $totalPages -gt 0) { $totalPages } else { 1000 }
        $pageFiles = New-Object System.Collections.Generic.List[string]
        for ($p = 1; $p -le $maxPages; $p++) {
            $pFile = Join-Path $tempDir "page_$p.svg"
            $res = Invoke-NativeTool $pdftocairo @('-svg', '-f', "$p", '-l', "$p", $inFull, $pFile)
            if ($res.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $pFile) -or (Get-Item -LiteralPath $pFile).Length -eq 0) {
                if ($p -eq 1 -or $null -ne $totalPages) {
                    $errMsg = Format-ShortErr $res.StdErr
                    [Console]::Error.WriteLine("pdftocairo failed on page $p (exit $($res.ExitCode)): $errMsg")
                    exit 1
                }
                break
            }
            $pageFiles.Add($pFile)
        }

        if ($pageFiles.Count -eq 0) {
            [Console]::Error.WriteLine('No vector SVG pages were produced by pdftocairo.')
            exit 2
        }

        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        $fs = [System.IO.File]::Create($finalOut)
        try {
            $targetStream = if ($compress) { New-Object System.IO.Compression.GZipStream($fs, [System.IO.Compression.CompressionLevel]::Optimal) } else { $fs }
            try {
                for ($idx = 0; $idx -lt $pageFiles.Count; $idx++) {
                    $pf = $pageFiles[$idx]
                    $svgText = [System.IO.File]::ReadAllText($pf, [System.Text.Encoding]::UTF8)
                    $svgText = Resolve-CairoSvgMasks $svgText
                    # Strip leading <?xml ...?> declaration from pages 2..N so multi-page SVG documents remain well-formed XML
                    if ($idx -gt 0) {
                        $svgText = [regex]::Replace($svgText, '^\s*<\?xml\b[^?]*\?>\s*', '')
                    }
                    $bytes = $utf8NoBom.GetBytes($svgText)
                    if ($bytes.Length -gt 0) {
                        $targetStream.Write($bytes, 0, $bytes.Length)
                    }
                }
            } finally {
                if ($compress) { $targetStream.Dispose() }
            }
        } finally {
            $fs.Dispose()
        }

        Write-Output "Finished creating $finalOut"
        exit 0
    }

    $pdftoppm = Find-PopplerExe 'pdftoppm.exe'
    if (-not $pdftoppm) {
        [Console]::Error.WriteLine('Poppler (pdftoppm.exe) not found. Install it with: winget install oschwartz10612.Poppler')
        exit 1
    }

    Write-Output "Converting $inFull to images..."
    $ppmRes = Invoke-NativeTool $pdftoppm @('-png', '-r', '300', $inFull, (Join-Path $tempDir 'out'))
    if ($ppmRes.ExitCode -ne 0) {
        $errMsg = Format-ShortErr $ppmRes.StdErr
        [Console]::Error.WriteLine("pdftoppm failed with exit code $($ppmRes.ExitCode): $errMsg")
        exit $ppmRes.ExitCode
    }

    $pngPages = Get-ChildItem -LiteralPath $tempDir -Filter 'out-*.png' | Sort-Object {
        if ($_.BaseName -match '(\d+)$') { [int]$matches[1] } else { 0 }
    }
    if (-not $pngPages -or $pngPages.Count -eq 0) {
        [Console]::Error.WriteLine('No page images found from pdftoppm.')
        exit 2
    }

    Write-Output 'Generating Write document...'
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $fs = [System.IO.File]::Create($finalOut)
    try {
        $targetStream = if ($compress) { New-Object System.IO.Compression.GZipStream($fs, [System.IO.Compression.CompressionLevel]::Optimal) } else { $fs }
        try {
            $sw = New-Object System.IO.StreamWriter($targetStream, $utf8NoBom)
            try {
                $sw.NewLine = "`n"
                $sw.WriteLine('<svg id="write-document" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">')
                $sw.WriteLine('<rect id="write-doc-background" width="100%" height="100%" fill="#808080"/>')

                foreach ($png in $pngPages) {
                    $pngBytes = [System.IO.File]::ReadAllBytes($png.FullName)
                    if ($pngBytes.Length -lt 24) { throw "Invalid PNG file: $($png.FullName)" }
                    $w2 = ([uint32]$pngBytes[16] -shl 24) -bor ([uint32]$pngBytes[17] -shl 16) -bor ([uint32]$pngBytes[18] -shl 8) -bor [uint32]$pngBytes[19]
                    $h2 = ([uint32]$pngBytes[20] -shl 24) -bor ([uint32]$pngBytes[21] -shl 16) -bor ([uint32]$pngBytes[22] -shl 8) -bor [uint32]$pngBytes[23]
                    $w = [int]($w2 / 2)
                    $h = [int]($h2 / 2)
                    $b64 = [Convert]::ToBase64String($pngBytes)

                    $sw.WriteLine("<svg class=`"write-page`" color-interpolation=`"linearRGB`" x=`"10`" y=`"10`" width=`"${w}px`" height=`"${h}px`" xmlns=`"http://www.w3.org/2000/svg`" xmlns:xlink=`"http://www.w3.org/1999/xlink`">")
                    $sw.WriteLine('  <g class="write-content write-v3" xruling="0" yruling="40" marginLeft="100" papercolor="#FFFFFF" rulecolor="#9F0000FF">')
                    $sw.WriteLine('    <g class="ruleline write-no-dup" shape-rendering="crispEdges">')
                    $sw.WriteLine("      <rect class=`"pagerect`" fill=`"#FFFFFF`" stroke=`"none`" x=`"0`" y=`"0`" width=`"$w`" height=`"$h`" />")
                    if ($foreground) { $sw.WriteLine('    </g>') }
                    $sw.WriteLine("      <image x=`"0`" y=`"0`" width=`"$w`" height=`"$h`" xlink:href=`"data:image/png;base64,$b64`"/>")
                    if (-not $foreground) { $sw.WriteLine('    </g>') }
                    $sw.WriteLine('  </g>')
                    $sw.WriteLine('</svg>')
                }

                $sw.WriteLine('</svg>')
            } finally {
                $sw.Dispose()
            }
        } finally {
            if ($compress) { $targetStream.Dispose() }
        }
    } finally {
        $fs.Dispose()
    }

    Write-Output "Finished creating $finalOut"
} finally {
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
