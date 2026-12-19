#requires -Version 5.1

#=======================================================================================================================
# Renderer and source inventory
#=======================================================================================================================
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

#-----------------------------------------------------------------------------------------------------------------------
$repoRoot = Split-Path -Parent $PSScriptRoot
$renderer = 'D:\msys64\ucrt64\bin\rsvg-convert.exe'
if (-not (Test-Path -LiteralPath $renderer -PathType Leaf)) {
    $renderer = (Get-Command rsvg-convert -CommandType Application).Source
}

#-----------------------------------------------------------------------------------------------------------------------
$manifestPath = Join-Path $PSScriptRoot 'manifest.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$sources = Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'svg') -File -Filter '*.svg' -Recurse |
    ForEach-Object { $_.FullName.Substring($repoRoot.Length + 1).Replace('\', '/') }

foreach ($difference in Compare-Object $manifest.assets.svg $sources) {
    throw "SVG inventory differs from manifest.json at $($difference.InputObject)"
}

#=======================================================================================================================
# Bitmap export and validation
#=======================================================================================================================
function Assert-TransparentBorder([string] $Path, [int] $Margin) {
    $bitmap = [System.Drawing.Bitmap]::new($Path)
    try {
        for ($inset = 0; $inset -lt $Margin; $inset++) {
            $right = $bitmap.Width - 1 - $inset
            $bottom = $bitmap.Height - 1 - $inset
            for ($x = $inset; $x -le $right; $x++) {
                if ($bitmap.GetPixel($x, $inset).A -or $bitmap.GetPixel($x, $bottom).A) {
                    throw "$Path requires a transparent $Margin px border. Found alpha in column $x at inset $inset."
                }
            }
            for ($y = $inset + 1; $y -lt $bottom; $y++) {
                if ($bitmap.GetPixel($inset, $y).A -or $bitmap.GetPixel($right, $y).A) {
                    throw "$Path requires a transparent $Margin px border. Found alpha in row $y at inset $inset."
                }
            }
        }
    }
    finally {
        $bitmap.Dispose()
    }
}

#-----------------------------------------------------------------------------------------------------------------------
function Export-GameBitmap($Asset, [string] $Source) {
    $output = Join-Path $repoRoot $Asset.png
    [void] [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($output))

    & $renderer --format png --width $Asset.width --height $Asset.height --output $output $Source
    if ($LASTEXITCODE -ne 0) {
        throw "rsvg-convert failed for $($Asset.svg) with exit code $LASTEXITCODE"
    }

    # The PNG signature and IHDR chunk header precede two big-endian dimensions.
    $bytes = [IO.File]::ReadAllBytes($output)
    $header = '89-50-4E-47-0D-0A-1A-0A-00-00-00-0D-49-48-44-52'
    if ($bytes.Length -le 33 -or [BitConverter]::ToString($bytes, 0, 16) -ne $header) {
        throw "Missing PNG header or payload in $output"
    }

    $width = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($bytes, 16))
    $height = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($bytes, 20))
    if ($width -ne $Asset.width -or $height -ne $Asset.height) {
        throw "$output is ${width}x$height, expected $($Asset.width)x$($Asset.height)"
    }

    if ($Asset.category -eq 'piece') {
        $margin = if ($Asset.id -like 'win_highlight_*') { 4 } else { 1 }
        Assert-TransparentBorder $output $margin
    }
}

#=======================================================================================================================
# Fixed-pitch UI font
#=======================================================================================================================
function Export-UiFont([string] $Path) {
    [void] [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    $bitmap = [Drawing.Bitmap]::new(16 * 24, 6 * 40)
    $family = [Drawing.FontFamily]::new('Consolas')
    $format = [Drawing.StringFormat]::GenericTypographic
    $outlines = [Drawing.Drawing2D.GraphicsPath]::new()
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    try {
        # Use unhinted outlines in pixel units to avoid ClearType colors and desktop DPI dependencies.
        # Cell zero is the space. Place all glyphs on the same baseline, leaving a gutter for linear filtering.
        for ($code = 33; $code -le 126; $code++) {
            $x = (($code - 32) % 16) * 24
            $y = (($code - 32) -shr 4) * 40
            $origin = [Drawing.Point]::new($x + 2, $y - 3)
            $outlines.AddString([string] [char] $code, $family, [int] [Drawing.FontStyle]::Bold, 36, $origin, $format)
        }
        $graphics.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $graphics.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::Half
        $graphics.FillPath([Drawing.Brushes]::White, $outlines)
        $graphics.Flush()

        # Keep coverage in alpha alone. GDI+ rounds partially covered whites when converting premultiplied colors.
        # White RGB even in the gutters prevents dark fringes when the atlas is filtered at fractional scales.
        for ($y = 0; $y -lt $bitmap.Height; $y++) {
            for ($x = 0; $x -lt $bitmap.Width; $x++) {
                $alpha = $bitmap.GetPixel($x, $y).A
                $bitmap.SetPixel($x, $y, [Drawing.Color]::FromArgb($alpha, 255, 255, 255))
            }
        }
        $bitmap.Save($Path, [Drawing.Imaging.ImageFormat]::Png)
    }
    finally {
        $graphics.Dispose()
        $outlines.Dispose()
        $format.Dispose()
        $family.Dispose()
        $bitmap.Dispose()
    }
}

#-----------------------------------------------------------------------------------------------------------------------
function Assert-UiFont([string] $Path) {
    $bitmap = [Drawing.Bitmap]::new($Path)
    try {
        if ($bitmap.Width -ne 384 -or $bitmap.Height -ne 240) {
            throw "Incorrect font atlas dimensions for $Path"
        }

        $ink = [bool[]]::new(96)
        for ($y = 0; $y -lt $bitmap.Height; $y++) {
            for ($x = 0; $x -lt $bitmap.Width; $x++) {
                $pixel = $bitmap.GetPixel($x, $y)
                if ($pixel.A -eq 0) { continue }
                if ($pixel.R -ne 255 -or $pixel.G -ne 255 -or $pixel.B -ne 255) {
                    throw "Non-white glyph pixel at ($x, $y) in $Path"
                }
                if (($x % 24) -in 0, 23 -or ($y % 40) -in 0, 39) {
                    throw "Glyph touches cell edge at ($x, $y) in $Path"
                }
                $ink[[Math]::Floor($y / 40) * 16 + [Math]::Floor($x / 24)] = $true
            }
        }
        for ($i = 0; $i -lt $ink.Length; $i++) {
            if ($ink[$i] -ne ($i -ge 1 -and $i -le 94)) {
                throw "Unexpected glyph coverage in cell $i of $Path"
            }
        }
    }
    finally {
        $bitmap.Dispose()
    }
}

#=======================================================================================================================
# Build all assets
#=======================================================================================================================
foreach ($asset in $manifest.assets) {
    Export-GameBitmap $asset (Join-Path $repoRoot $asset.svg)
}

Write-Output "Rendered and verified $($manifest.assets.Count) assets into data/texture/."
Write-Output 'Verified transparent borders on all piece sprites, including 4 px on win highlights.'

#-----------------------------------------------------------------------------------------------------------------------
$fontPath = Join-Path $repoRoot 'data/font/ui_font.png'
Export-UiFont $fontPath
Assert-UiFont $fontPath
Write-Output 'Rendered and verified printable ASCII (32-126) in 24x40 cells in data/font/ui_font.png.'
