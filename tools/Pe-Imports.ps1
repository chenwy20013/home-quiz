# Minimal PE import-table reader for dependency verification (Windows PowerShell 5.1 compatible).
# Usage: . "$PSScriptRoot\Pe-Imports.ps1"; @(Get-PeImportedDlls -Path 'C:\path\app.exe')
# Parses the PE32/PE32+ optional header data directory 1 (import table) and returns imported DLL names.
function Convert-PeRvaToOffset {
    param(
        [uint32]$Rva,
        [object[]]$Sections,
        [int]$FileLength
    )
    foreach ($s in $Sections) {
        $start = [int64]$s.VirtualAddress
        $end = $start + [int64]$s.VirtualSize
        if ([int64]$Rva -ge $start -and [int64]$Rva -lt $end) {
            $off = [int64]$s.RawPointer + ([int64]$Rva - $start)
            if ($off -ge 0 -and $off -lt $FileLength) { return [int]$off }
        }
    }
    return -1
}

function Get-PeImportedDlls {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    $full = [IO.Path]::GetFullPath($Path)
    $bytes = [IO.File]::ReadAllBytes($full)
    $len = $bytes.Length
    if ($len -lt 64 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { throw ("Not a PE file (missing MZ): " + $full) }
    $peOffset = [BitConverter]::ToInt32($bytes, 0x3C)
    if ($peOffset -lt 0 -or ($peOffset + 24) -gt $len) { throw ("Invalid PE offset: " + $full) }
    if ($bytes[$peOffset] -ne 0x50 -or $bytes[$peOffset + 1] -ne 0x45 -or $bytes[$peOffset + 2] -ne 0 -or $bytes[$peOffset + 3] -ne 0) {
        throw ("Missing PE signature: " + $full)
    }
    $coff = $peOffset + 4
    $numSections = [int][BitConverter]::ToUInt16($bytes, $coff + 2)
    $sizeOfOptionalHeader = [int][BitConverter]::ToUInt16($bytes, $coff + 16)
    $opt = $coff + 20
    if ($opt + $sizeOfOptionalHeader -gt $len) { throw ("Truncated optional header: " + $full) }
    $magic = [BitConverter]::ToUInt16($bytes, $opt)
    if ($magic -eq 0x20B) { $dataDir = $opt + 112 }
    elseif ($magic -eq 0x10B) { $dataDir = $opt + 96 }
    else { throw ("Unsupported PE optional header magic 0x" + $magic.ToString('X') + ": " + $full) }
    if ($dataDir + 16 -gt $len) { throw ("Truncated data directories: " + $full) }
    $importRva = [BitConverter]::ToUInt32($bytes, $dataDir + 8)
    if ($importRva -eq 0) { return }

    $sections = @()
    $secOff = $opt + $sizeOfOptionalHeader
    for ($i = 0; $i -lt $numSections; $i++) {
        $o = $secOff + ($i * 40)
        if ($o + 40 -gt $len) { throw ("Truncated section table: " + $full) }
        $vsize = [BitConverter]::ToUInt32($bytes, $o + 8)
        $vaddr = [BitConverter]::ToUInt32($bytes, $o + 12)
        $rawSize = [BitConverter]::ToUInt32($bytes, $o + 16)
        $rawPtr = [BitConverter]::ToUInt32($bytes, $o + 20)
        $mappedSize = $vsize
        if ($rawSize -gt $mappedSize) { $mappedSize = $rawSize }
        $sections += [pscustomobject]@{
            VirtualAddress = $vaddr
            VirtualSize    = $mappedSize
            RawPointer     = $rawPtr
        }
    }

    $names = @()
    $off = Convert-PeRvaToOffset -Rva $importRva -Sections $sections -FileLength $len
    if ($off -lt 0) { throw ("Import table RVA not mapped: " + $full) }
    while ($off + 20 -le $len) {
        $origFirstThunk = [BitConverter]::ToUInt32($bytes, $off)
        $timeDateStamp = [BitConverter]::ToUInt32($bytes, $off + 4)
        $forwarderChain = [BitConverter]::ToUInt32($bytes, $off + 8)
        $nameRva = [BitConverter]::ToUInt32($bytes, $off + 12)
        $firstThunk = [BitConverter]::ToUInt32($bytes, $off + 16)
        if ($origFirstThunk -eq 0 -and $timeDateStamp -eq 0 -and $forwarderChain -eq 0 -and $nameRva -eq 0 -and $firstThunk -eq 0) { break }
        if ($nameRva -eq 0) { throw ("Invalid import descriptor with empty name in " + $full) }
        $nameOff = Convert-PeRvaToOffset -Rva $nameRva -Sections $sections -FileLength $len
        if ($nameOff -lt 0) { throw ("Import DLL name RVA not mapped in " + $full) }
        $sb = New-Object System.Text.StringBuilder
        $p = $nameOff
        while ($p -lt $len -and $bytes[$p] -ne 0 -and $sb.Length -lt 512) {
            [void]$sb.Append([char]$bytes[$p])
            $p++
        }
        if ($sb.Length -gt 0) { $names += $sb.ToString() }
        $off += 20
    }
    return $names
}
