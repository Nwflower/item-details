#Requires -Version 7.4
<#
.SYNOPSIS
  发布包必须同时通过旧版 v3 回放与游戏自带扫描器（v4+），以及跨版本与性能静态守护。
.DESCRIPTION
  v3（100-Rev12 及更早）用 tests/ScannerV3Replay 的回放件，游戏自带扫描器读取实际 ModScanner.VERSION（1.0.0 为 v4，1.0.1.5 为 v5）。
  两版都要求：扫到方法、Refused 为假、Capabilities 与 HardFlags 为空；v4+ 另要求
  Pending 与 DeprecatedCapabilities 为空。
  同时做两项静态守护：1) 禁止 1.0.1 专属类型字符串反射（保护 1.0.0 v4）；2) 禁止对夜间化学跳过优化的敏感目标打补丁（含 HarmonyPatch 特性与显式 PatchScope/Harmony.Patch）。
#>
param(
    [Parameter(Mandatory)][string]$GameDir,
    [Parameter(Mandatory)][string]$Package
)
$ErrorActionPreference = 'Stop'
$managed = Join-Path (Resolve-Path -LiteralPath $GameDir).Path 'Probably Stolen_Data/Managed'
$replayDir = Join-Path $PSScriptRoot 'ScannerV3Replay'
$sources = Join-Path $replayDir 'sources'

$requiredSources = @('ModScanner', 'ModScanResult', 'ModScanFinding', 'ModSteamRules', 'ModSteamUse')
$missingSources = @($requiredSources | Where-Object {
    -not (Test-Path -LiteralPath (Join-Path $sources "$_.cs") -PathType Leaf)
})
if ($missingSources.Count -gt 0) {
    throw ("缺少 v3 扫描器源码：{0}。来源与重建方式见 tests/ScannerV3Replay/README.md。" -f
        ($missingSources -join ', '))
}

foreach ($name in @('DseCecil.dll', '0Harmony.dll', 'UnityEngine.CoreModule.dll', 'Assembly-CSharp.dll')) {
    [System.Reflection.Assembly]::LoadFrom((Join-Path $managed $name)) | Out-Null
}

& dotnet build (Join-Path $replayDir 'ScannerV3Replay.csproj') -c Release --nologo "-p:ManagedDir=$managed" |
    Out-Null
if ($LASTEXITCODE -ne 0) { throw 'v3 扫描器回放件编译失败。' }
$replayPath = Join-Path $replayDir 'bin/Release/netstandard2.1/ScannerV3Replay.dll'
if (-not (Test-Path -LiteralPath $replayPath -PathType Leaf)) { throw "找不到回放件：$replayPath" }

$private = [System.Reflection.BindingFlags]'NonPublic,Static'
$replay = [System.Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $replayPath).Path)
$replayScanner = $replay.GetType('ModScanner', $true)
$replayResult = $replay.GetType('ModScanResult', $true)
# 回放件与游戏程序集都定义了 ModScanner，不能靠 [ModScanner] 解析，否则可能拿到回放件。
$nativeAssembly = [System.Reflection.Assembly]::LoadFrom((Join-Path $managed 'Assembly-CSharp.dll'))
$nativeScanner = $nativeAssembly.GetType('ModScanner', $true)
$nativeResult = $nativeAssembly.GetType('ModScanResult', $true)

# 区分回放件（v3）与游戏自带扫描器（v4+）：读 ModScanner.VERSION，不把 v5 误报成 v4。
$replayLooksV4 = $null -ne $replayResult.GetField('Pending') -or
    $null -ne $replayResult.GetProperty('DeprecatedCapabilities')
$nativeVersionField = $nativeScanner.GetField('VERSION', [System.Reflection.BindingFlags]'Public,NonPublic,Static')
$nativeVersion = if ($null -ne $nativeVersionField) { [int]$nativeVersionField.GetValue($null) } else { 0 }
$nativeHasWarnings = $null -ne $nativeResult.GetField('Pending') -and
    $null -ne $nativeResult.GetProperty('DeprecatedCapabilities')
if ($replayLooksV4) {
    throw 'ScannerV3Replay 编出来的不是 v3（带 v4+ 的 Pending 或 DeprecatedCapabilities）。按 tests/ScannerV3Replay/README.md 重新导出源码。'
}
if ($nativeVersion -lt 4 -or -not $nativeHasWarnings) {
    throw "游戏目录里的扫描器版本为 v$nativeVersion（需 ≥ v4 且带 Pending/DeprecatedCapabilities），本机结论不可用。"
}
$nativeLabel = "scanner v$nativeVersion"
Write-Output "PASS 回放件是 scanner v3，游戏扫描器是 $nativeLabel"

function Assert-CapabilityFree([string]$Label, $Scan, [switch]$V4) {
    if ($null -eq $Scan) { throw "$Label 没有返回扫描结果。" }
    $problems = [System.Collections.Generic.List[string]]::new()
    if ($Scan.MethodsScanned -le 0) { $problems.Add("扫描方法数为 $($Scan.MethodsScanned)") }
    if ($Scan.Refused) { $problems.Add('Refused') }
    if ($Scan.Error) { $problems.Add("Error: $($Scan.Error)") }
    if (@($Scan.Capabilities).Count -gt 0) {
        $problems.Add('Capabilities: ' + (@($Scan.Capabilities) -join ', '))
    }
    if (@($Scan.HardFlags).Count -gt 0) {
        $problems.Add('HardFlags: ' + (@($Scan.HardFlags | ForEach-Object { $_.ToString() }) -join '; '))
    }
    if ($V4) {
        if (@($Scan.Pending).Count -gt 0) {
            $problems.Add('Pending: ' + (@($Scan.Pending | ForEach-Object { $_.ToString() }) -join '; '))
        }
        if (@($Scan.DeprecatedCapabilities).Count -gt 0) {
            $problems.Add('DeprecatedCapabilities: ' + (@($Scan.DeprecatedCapabilities) -join ', '))
        }
    }
    if ($problems.Count -gt 0) {
        foreach ($finding in @($Scan.Findings)) {
            if ($finding) { Write-Output ('  ' + $finding.ToString()) }
        }
        throw ("{0} 未通过：{1}" -f $Label, ($problems -join '；'))
    }
    $extra = if ($V4) { '、无预警' } else { '' }
    Write-Output ("PASS {0}（{1} 个方法，无能力、无硬拒{2}）" -f $Label, $Scan.MethodsScanned, $extra)
}

$packagePath = (Resolve-Path -LiteralPath $Package).Path
$temp = Join-Path ([System.IO.Path]::GetTempPath()) ('item-details-scan-' + [guid]::NewGuid().ToString('N'))
[System.IO.Compression.ZipFile]::ExtractToDirectory($packagePath, $temp)
try {
    $manifests = @(Get-ChildItem -LiteralPath $temp -Recurse -File -Filter 'manifest.xml')
    if ($manifests.Count -ne 1) {
        throw ("发布包里应当恰好有一个 manifest.xml，实际 {0} 个。" -f $manifests.Count)
    }
    $folder = $manifests[0].Directory.FullName
    [xml]$manifest = Get-Content -LiteralPath $manifests[0].FullName -Raw
    [string[]]$assemblies = @($manifest.Manifest.Assemblies.Assembly | ForEach-Object {
        $assemblyPath = Join-Path $folder ([string]$_)
        if (-not (Test-Path -LiteralPath $assemblyPath -PathType Leaf)) {
            throw "manifest 声明的程序集不存在：$_"
        }
        $assemblyPath
    })
    if ($assemblies.Count -eq 0) { throw '发布包的 manifest 没有声明任何程序集。' }

    # 离线没有 Unity 的程序集注册表，用安装目录里的全部程序集名当允许清单。
    [string[]]$allowed = @(Get-ChildItem -LiteralPath $managed -Filter '*.dll' -File |
        ForEach-Object BaseName)
    $arguments = [object[]]@($assemblies, $allowed, $folder, $false)
    Assert-CapabilityFree 'scanner v3' ($replayScanner.GetMethod('Scan').Invoke($null, $arguments))
    Assert-CapabilityFree $nativeLabel ($nativeScanner.GetMethod('Scan').Invoke($null, $arguments)) -V4

    # 跨版本静态守护：
    # 1) 1.0.1 才新增的游戏类型名不能经 Type.GetType/TypeByName 写进发布包，否则 1.0.0（scanner v4）会判成 reflection-external 拒载；
    # 2) 不 patch 1.0.1.5 夜间化学跳过优化的敏感目标（ChemicalHelper、WaterHelper.IsEmpty/IsWet/GetTotalVolume、Liquid.GetCurrentPartFromId）。
    $v101OnlyTypes = @(
        'HackedKeycardHelper', 'DeconstructorHelper', 'RecyclerHelper',
        'PipetteHelper', 'AmmoPressHelper', 'MachineAmmoPress',
        'MachineDeconstructor', 'MachineRecycler', 'RuinedMachineHelper'
    )
    $chemicalPatchForbidden = @('IsEmpty', 'IsWet', 'GetTotalVolume')
    $forbiddenHits = [System.Collections.Generic.List[string]]::new()
    $allTypesQueue = [System.Collections.Generic.Queue[DseCecil.TypeDefinition]]::new()
    foreach ($asmPath in $assemblies) {
        $modDef = [DseCecil.ModuleDefinition]::ReadModule($asmPath)
        try {
            foreach ($topType in $modDef.Types) { $allTypesQueue.Enqueue($topType) }
            while ($allTypesQueue.Count -gt 0) {
                $type = $allTypesQueue.Dequeue()
                foreach ($nested in $type.NestedTypes) { $allTypesQueue.Enqueue($nested) }
                $patchHolders = @($type) + @($type.Methods)
                foreach ($holder in $patchHolders) {
                    foreach ($attr in $holder.CustomAttributes) {
                        if ($attr.AttributeType.Name -ne 'HarmonyPatch') { continue }
                        $targetTypeName = $null
                        $targetMethodName = $null
                        foreach ($arg in $attr.ConstructorArguments) {
                            if ($arg.Value -is [DseCecil.TypeReference]) { $targetTypeName = $arg.Value.FullName }
                            elseif ($arg.Value -is [string]) { $targetMethodName = $arg.Value }
                        }
                        if ($targetTypeName -eq 'ChemicalHelper' -or
                            ($targetTypeName -eq 'WaterHelper' -and $targetMethodName -in $chemicalPatchForbidden) -or
                            ($targetTypeName -eq 'Liquid' -and $targetMethodName -eq 'GetCurrentPartFromId')) {
                            $forbiddenHits.Add("$($holder.FullName) 对 $targetTypeName.$targetMethodName 打了 HarmonyPatch（会关闭 1.0.1.5 夜间稳定容器跳过优化）")
                        }
                    }
                }
                foreach ($method in $type.Methods) {
                    if (-not $method.HasBody) { continue }
                    $ins = $method.Body.Instructions
                    $callsPatch = $false
                    $refsChemicalHelper = $false
                    $refsWaterHelper = $false
                    $refsLiquid = $false
                    $methodStrings = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
                    for ($i = 0; $i -lt $ins.Count; $i++) {
                        $op = $ins[$i].OpCode.Name
                        if ($op -eq 'ldstr') {
                            $str = [string]$ins[$i].Operand
                            [void]$methodStrings.Add($str)
                            foreach ($only101 in $v101OnlyTypes) {
                                if ($str -eq $only101 -or $str.StartsWith("$only101,", [System.StringComparison]::Ordinal)) {
                                    $forbiddenHits.Add("$($type.FullName).$($method.Name) 引用 1.0.1 专属类型字符串 '$str'")
                                }
                            }
                        }
                        elseif ($op -eq 'ldtoken' -and $ins[$i].Operand -is [DseCecil.TypeReference]) {
                            $tokName = $ins[$i].Operand.FullName
                            if ($tokName -eq 'ChemicalHelper') { $refsChemicalHelper = $true }
                            elseif ($tokName -eq 'WaterHelper') { $refsWaterHelper = $true }
                            elseif ($tokName -eq 'Liquid') { $refsLiquid = $true }
                        }
                        elseif (($op -eq 'call' -or $op -eq 'callvirt') -and $ins[$i].Operand -is [DseCecil.MethodReference]) {
                            $callee = $ins[$i].Operand
                            if ($callee.Name -eq 'Patch' -and
                                ($callee.DeclaringType.Name -eq 'PatchScope' -or $callee.DeclaringType.Name -eq 'Harmony')) {
                                $callsPatch = $true
                            }
                        }
                    }
                    if ($callsPatch) {
                        if ($refsChemicalHelper) {
                            $forbiddenHits.Add("$($type.FullName).$($method.Name) 显式 patch 了 ChemicalHelper（会关闭 1.0.1.5 夜间稳定容器跳过优化）")
                        }
                        if ($refsWaterHelper) {
                            foreach ($wm in $chemicalPatchForbidden) {
                                if ($methodStrings.Contains($wm)) {
                                    $forbiddenHits.Add("$($type.FullName).$($method.Name) 显式 patch 了 WaterHelper.$wm（会关闭 1.0.1.5 夜间稳定容器跳过优化）")
                                }
                            }
                        }
                        if ($refsLiquid -and $methodStrings.Contains('GetCurrentPartFromId')) {
                            $forbiddenHits.Add("$($type.FullName).$($method.Name) 显式 patch 了 Liquid.GetCurrentPartFromId（会关闭 1.0.1.5 夜间稳定容器跳过优化）")
                        }
                    }
                }
            }
        }
        finally { $modDef.Dispose() }
    }
    if ($forbiddenHits.Count -gt 0) {
        throw ("跨版本与性能守护未通过：" + ($forbiddenHits -join '；'))
    }
    Write-Output 'PASS 跨版本类型守护与夜间化学优化守护（无 1.0.1 专属类型反射字符串，无敏感 HarmonyPatch）'
}
finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
