param(
    [string]$GameDir = $env:PS_GAME_DIR,
    [string]$CandidateDll = (Join-Path $PSScriptRoot '../bin/Release/netstandard2.1/ItemDetails.dll')
)
$ErrorActionPreference = 'Stop'
if (-not $GameDir) { throw 'Pass -GameDir or set PS_GAME_DIR to the installed game directory.' }
$managed = Join-Path $GameDir 'Probably Stolen_Data/Managed'
foreach ($file in @('UnityEngine.CoreModule.dll', 'Unity.TextMeshPro.dll', 'Unity.ResourceManager.dll', 'Unity.Localization.dll', '0Harmony.dll', 'Assembly-CSharp.dll')) {
    [System.Reflection.Assembly]::LoadFrom((Join-Path $managed $file)) | Out-Null
}
$candidate = [System.Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $CandidateDll).Path)
$static = [System.Reflection.BindingFlags]'NonPublic, Static'
$amount = $candidate.GetType('ItemDetails.WaterInfo', $true).GetMethod('Amount', $static)
$fingerprint = $candidate.GetType('ItemDetails.ItemValueFingerprint', $true).GetMethod('TryRead', $static)
$signature = $candidate.GetType('ItemDetails.ContainerItemSignature', $true)
$capture = $signature.GetMethod('Capture', $static)
$matches = $signature.GetMethod('Matches', $static)

function New-ProbeItem {
    # Avoid constructing a Unity rendering object; these consumers read only managed fields/children.
    $item = [System.Runtime.CompilerServices.RuntimeHelpers]::GetUninitializedObject([GameItemElement])
    $item.identifier = 'offline_contract_probe'
    $item.uniqueId = 17
    $item.name = 'Probe'
    $item.unitCount = 1
    $item.modifiedState = [TagSystem]::new()
    $item.itemFeatures = [System.Collections.Generic.List[ItemFeature]]::new()
    return $item
}
function Read-Fingerprint($Item) {
    [object[]]$arguments = @($Item, 0L)
    if (-not $fingerprint.Invoke($null, $arguments)) { throw 'Production fingerprint could not read the sample.' }
    return $arguments[1]
}
function Assert-True([bool]$Condition, [string]$Name) {
    if (-not $Condition) { throw ('FAIL ' + $Name) }
    Write-Output ('PASS ' + $Name)
}

$previousCulture = [System.Globalization.CultureInfo]::CurrentCulture
try {
    [System.Globalization.CultureInfo]::CurrentCulture = [System.Globalization.CultureInfo]::InvariantCulture
    # 游戏的 FormatAmount 向下舍入（截断），不是四舍五入：2999 µl 报 2.99 mL，不是 3.00 mL。
    # 这样显示的液量永远不超过容器实际容量，期望值必须照它写。
    foreach ($case in @(
        @(49, '49 uL'), @(50, '50 uL'), @(600, '600 uL'), @(602, '602 uL'),
        @(999, '999 uL'), @(1000, '1.00 mL'), @(1001, '1.00 mL'), @(1999, '1.99 mL'),
        @(2999, '2.99 mL'), @(3000, '3.00 mL'),
        @(1000000, '1.00 L'), @(1000001, '1.00 L'), @([int]::MaxValue, '2147.48 L')
    )) {
        $actual = $amount.Invoke($null, @([int]$case[0]))
        Assert-True ($actual -eq $case[1]) ('active dose ' + $case[0] + ' => ' + $actual)
    }
}
finally { [System.Globalization.CultureInfo]::CurrentCulture = $previousCulture }

$item = New-ProbeItem
$tag = [TagState]::new('DURABILITY_TAG', 'Durability')
$tag.valueEnabled = $true
$tag.valueInt = 400
$item.modifiedState.dict.Add('DURABILITY_TAG', $tag)
$healthy = Read-Fingerprint $item
Assert-True ($healthy -eq (Read-Fingerprint $item)) 'stable value state has a stable fingerprint'
$tag.valueInt = 0
$exhausted = Read-Fingerprint $item
Assert-True ($healthy -ne $exhausted) 'filter wear invalidates value fingerprint'
$tag.valueEnabled = $false
Assert-True ($exhausted -ne (Read-Fingerprint $item)) 'tag enabled state invalidates value fingerprint'
Assert-True ($item.modifiedState.dict.Count -eq 1) 'fingerprint reads do not insert tags'

$items = [System.Collections.Generic.List[GameItem]]::new()
$items.Add($item)
$snapshot = $capture.Invoke($null, [object[]](,$items))
Assert-True ([bool]$matches.Invoke($null, @($snapshot, $items))) 'unchanged children match'
$item.unitCount = 2
Assert-True (-not [bool]$matches.Invoke($null, @($snapshot, $items))) 'stack change invalidates container signature'
$item.unitCount = 1
$item.name = 'Renamed'
Assert-True (-not [bool]$matches.Invoke($null, @($snapshot, $items))) 'rename invalidates container signature'
$replacement = New-ProbeItem
$replacement.name = $item.name
$replacement.modifiedState.dict.Add('DURABILITY_TAG', $tag)
$items[0] = $replacement
Assert-True (-not [bool]$matches.Invoke($null, @($snapshot, $items))) 'same-count replacement invalidates container signature'

# Nightly exchange previews use the game's conditions without invoking any settlement callbacks.
$preview = $candidate.GetType('ItemDetails.TrashExchangePreview', $true).GetMethod('Preview', $static)
$exchange = [Runtime.CompilerServices.RuntimeHelpers]::GetUninitializedObject([ExchangeManager])
$exchange.activeBarter = [System.Collections.Generic.List[ExchangeBarter]]::new()
$exchange.promotionalBarter = [System.Collections.Generic.List[ExchangeBarter]]::new()
$exchange.activePromotionalBarterIds = [System.Collections.Generic.List[string]]::new()
$filter = [ExchangeList]::FilterBarter()
$exchange.activeBarter.Add($filter)
$dust = [ExchangeList]::DreamDustBarter()
$exchange.activeBarter.Add($dust)
$promo = [ExchangeList]::ImprovedDreamDustBarter()
$exchange.promotionalBarter.Add($promo)
$stock = [System.Collections.Generic.List[GameItem]]::new()

function Add-ExchangeItem([string]$Id, [int]$Count, [int]$Purity = -1) {
    $sample = New-ProbeItem
    $sample.identifier = $Id
    $sample.unitCount = $Count
    if ($Purity -ge 0) {
        $purityTag = [TagState]::new('CHEMICAL_PRODUCT_PURITY_TAG','Purity')
        $purityTag.valueEnabled = $true
        $purityTag.valueDouble = $Purity
        $sample.modifiedState.dict.Add($purityTag.identifier, $purityTag)
    }
    $stock.Add($sample)
}
function Get-ExchangePreview { $preview.Invoke($null, @($exchange, $stock)) }

Add-ExchangeItem 'water_filter' 3
Assert-True (@(Get-ExchangePreview).Count -eq 0) 'a stack cannot satisfy multiple exchange requirements'
Add-ExchangeItem 'water_filter' 1
Add-ExchangeItem 'water_filter' 1
Assert-True ((@(Get-ExchangePreview) -join '|') -eq 'Water filter') 'fixed exchange reward previews before nightly counters reset'
Assert-True ($stock.Count -eq 3 -and $stock[0].unitCount -eq 3 -and $filter.currentBarterCounter -eq 0) 'preview preserves stock and nightly counters'
$nativeFilter = $filter.onAccept
$replacementCallback = [Action[System.Collections.Generic.List[GameItem]]]{ throw 'Preview ran the settlement callback' }
$filter.onAccept = $replacementCallback
Assert-True (@(Get-ExchangePreview).Count -eq 0) 'a replacement callback with the vanilla ID hides the reward without running it'
$filter.onAccept = $nativeFilter
1..4 | ForEach-Object { Add-ExchangeItem 'dream_dust' 1 29 }
Assert-True ((@(Get-ExchangePreview) -join '|') -eq 'No reward (Dream Dust purity too low)|Water filter') 'inactive promotions do not override the base trade'
$exchange.activePromotionalBarterIds.Add($promo.identifier)
Assert-True ((@(Get-ExchangePreview) -join '|') -eq 'Bandage ×2|Water filter') 'higher-priority promotion reserves shared inputs'
$nativePromo = $promo.onAccept
$promo.onAccept = $replacementCallback
Assert-True ((@(Get-ExchangePreview) -join '|') -eq 'Water filter') 'hidden promotion still reserves its inputs and leaves unrelated previews visible'
$promo.onAccept = $nativePromo
$promo.barterCounterPerNight = 0
Assert-True ((@(Get-ExchangePreview) -join '|') -eq 'No reward (Dream Dust purity too low)|Water filter') 'zero nightly quota skips the offer'

$exchange.activeBarter.Add([ExchangeList]::CommandKeycardBarter())
Add-ExchangeItem 'cmd_keycard' 1
Assert-True ((Get-ExchangePreview) -contains 'Two draws from: Security keycard / Engineering keycard / Medical keycard') 'random keycards list all concrete candidates'
$exchange.activeBarter.Add([ExchangeList]::ModuleBarter())
foreach ($id in @('system_module_performance', 'system_module_quality')) {
    Add-ExchangeItem $id 1
    $moduleTag = [TagState]::new('MODULE','MODULE')
    $moduleTag.valueEnabled = $true
    $stock[$stock.Count - 1].modifiedState.dict.Add('MODULE',$moduleTag)
}
[ExchangeList]::modulePool.Add('probe_modded_module')
[ExchangeList]::modulePoolOdd.Add(15)
try {
    $moduleReward = (Get-ExchangePreview) | Where-Object { $_.Contains('Capped neural core') }
    Assert-True ($moduleReward.Contains('probe_modded_module')) 'module candidates read the live modded reward pool'
    Assert-True (!$moduleReward.Contains('Performance module') -and !$moduleReward.Contains('Quality module')) 'submitted modules are excluded from the candidates'
}
finally {
    [ExchangeList]::modulePool.RemoveAt([ExchangeList]::modulePool.Count - 1)
    [ExchangeList]::modulePoolOdd.RemoveAt([ExchangeList]::modulePoolOdd.Count - 1)
}

# 1.0.1+: hacked blank keycard stored charges, two-pass command wildcard, cross-pass quota, and read-only tags.
if ($null -ne [ExchangeBarter].GetMethod('TryAccept', [type[]]@([bool]))) {
    $hkExchange = [Runtime.CompilerServices.RuntimeHelpers]::GetUninitializedObject([ExchangeManager])
    $hkExchange.activeBarter = [System.Collections.Generic.List[ExchangeBarter]]::new()
    $hkExchange.promotionalBarter = [System.Collections.Generic.List[ExchangeBarter]]::new()
    $hkExchange.activePromotionalBarterIds = [System.Collections.Generic.List[string]]::new()
    $secCrate = [ExchangeList]::SecCrateBarter()
    $medCrate = [ExchangeList]::MedCrateBarter()
    $hkExchange.activeBarter.Add($secCrate)
    $hkExchange.activeBarter.Add($medCrate)

    $hkStock = [System.Collections.Generic.List[GameItem]]::new()
    $card = New-ProbeItem
    $card.identifier = 'hacked_blank_keycard'
    $hkTag = [TagState]::new('HACKED_KEYCARD_TAG', 'Hacked')
    $hkTag.valueEnabled = $true
    $card.modifiedState.dict.Add('HACKED_KEYCARD_TAG', $hkTag)
    $chargesTag = [TagState]::new('HACKED_KEYCARD_CHARGES_STRING', 'Charges')
    $chargesTag.valueEnabled = $true
    $secNeed = $secCrate.conditions.Count
    $medNeed = $medCrate.conditions.Count
    # (secNeed - 1) stored SEC charges + 1 physical sec_keycard pays sec_crate in pass 1 without touching COMMAND charges.
    $chargesTag.valueString = "LOCK_ID_SEC=$($secNeed - 1);LOCK_ID_COMMAND=$($medNeed - 1)"
    $card.modifiedState.dict.Add('HACKED_KEYCARD_CHARGES_STRING', $chargesTag)
    $hkStock.Add($card)
    $physSec = New-ProbeItem
    $physSec.identifier = 'sec_keycard'
    $hkStock.Add($physSec)
    $hkResult1 = @($preview.Invoke($null, @($hkExchange, $hkStock)))
    Assert-True (($hkResult1 -join '|') -eq 'Security crate') 'hacked keycard combines with physical card and preserves quota across passes'
    Assert-True ($chargesTag.valueString -eq "LOCK_ID_SEC=$($secNeed - 1);LOCK_ID_COMMAND=$($medNeed - 1)" -and $card.modifiedState.dict.Count -eq 2) 'hacked keycard preview does not mutate card tags'

    # Give enough COMMAND charges (no MED charges): pass 1 skips med_crate, pass 2 pays med_crate via command wildcard.
    $chargesTag.valueString = "LOCK_ID_SEC=$($secNeed - 1);LOCK_ID_COMMAND=$medNeed"
    $hkResult2 = @($preview.Invoke($null, @($hkExchange, $hkStock)))
    Assert-True (($hkResult2 -join '|') -eq 'Security crate|Medical crate') 'pass 2 uses remaining command wildcard charges after pass 1 exact matches'

    # Same-card physical + stored-access symmetry: vanilla FindStoredAccess does not exclude a card already chosen physically in the same offer.
    $symStock = [System.Collections.Generic.List[GameItem]]::new()
    $symCard = New-ProbeItem
    $symCard.identifier = 'hacked_blank_keycard'
    $symHkTag = [TagState]::new('HACKED_KEYCARD_TAG', 'Hacked')
    $symHkTag.valueEnabled = $true
    $symCard.modifiedState.dict.Add('HACKED_KEYCARD_TAG', $symHkTag)
    $symChargesTag = [TagState]::new('HACKED_KEYCARD_CHARGES_STRING', 'Charges')
    $symChargesTag.valueEnabled = $true
    $symChargesTag.valueString = 'LOCK_ID_SEC=1'
    $symCard.modifiedState.dict.Add('HACKED_KEYCARD_CHARGES_STRING', $symChargesTag)
    $symStock.Add($symCard)
    foreach ($order in @('phys_first', 'charge_first')) {
        $symEx = [Runtime.CompilerServices.RuntimeHelpers]::GetUninitializedObject([ExchangeManager])
        $symEx.activeBarter = [System.Collections.Generic.List[ExchangeBarter]]::new()
        $symEx.promotionalBarter = [System.Collections.Generic.List[ExchangeBarter]]::new()
        $symEx.activePromotionalBarterIds = [System.Collections.Generic.List[string]]::new()
        $symOffer = [ExchangeList]::FilterBarter()
        $symOffer.conditions.Clear()
        $cPhys = [BarterCondition]::new()
        $cPhys.requiredItemId = 'hacked_blank_keycard'
        $cSec = [BarterCondition]::new()
        $cSec.requiredItemId = 'sec_keycard'
        if ($order -eq 'phys_first') {
            $symOffer.conditions.Add($cPhys)
            $symOffer.conditions.Add($cSec)
        } else {
            $symOffer.conditions.Add($cSec)
            $symOffer.conditions.Add($cPhys)
        }
        $symEx.activeBarter.Add($symOffer)
        $symRes = @($preview.Invoke($null, @($symEx, $symStock)))
        Assert-True (($symRes -join '|') -eq 'Water filter') "same hacked card pays both physical and stored charge ($order)"
    }
}

# Read-only liquid & locked-container helpers must never insert missing tags into real items.
$gameReadType = $candidate.GetType('ItemDetails.GameRead', $true)
$liquidTotalMethod = $gameReadType.GetMethod('LiquidTotalVolume', $static, $null, [type[]]@([GameItem], [System.Collections.Generic.IEnumerable[string]]), $null)
$liquidEmptyMethod = $gameReadType.GetMethod('LiquidIsEmpty', $static, $null, [type[]]@([GameItem], [System.Collections.Generic.IEnumerable[string]]), $null)
$lockedIsLockedMethod = $candidate.GetType('ItemDetails.LockedContainer', $true).GetMethod('IsLocked', $static)
$probePartKeys = [string[]]@('PROBE_WATER_CURRENT_PART', 'PROBE_METAL_CURRENT_PART')
$roBottle = New-ProbeItem
$roTag = [TagState]::new('LIQUID_CONTAINER_TAG', 'Container')
$roTag.valueEnabled = $true
$roBottle.modifiedState.dict.Add('LIQUID_CONTAINER_TAG', $roTag)
Assert-True ([int]$liquidTotalMethod.Invoke($null, @($roBottle, $probePartKeys)) -eq 0) 'read-only LiquidTotalVolume returns 0 on container with no liquid tags'
Assert-True ([bool]$liquidEmptyMethod.Invoke($null, @($roBottle, $probePartKeys))) 'read-only LiquidIsEmpty returns true on container with no liquid tags'
Assert-True ($roBottle.modifiedState.dict.Count -eq 1 -and $roBottle.modifiedState.dict.ContainsKey('LIQUID_CONTAINER_TAG')) 'read-only liquid checks do not insert missing liquid tags'
$liqTag = [TagState]::new('PROBE_WATER_CURRENT_PART', 'Liquid')
$liqTag.valueEnabled = $true
$liqTag.valueInt = 75
$roBottle.modifiedState.dict.Add('PROBE_WATER_CURRENT_PART', $liqTag)
Assert-True ([int]$liquidTotalMethod.Invoke($null, @($roBottle, $probePartKeys)) -eq 75) 'read-only LiquidTotalVolume sums present liquid parts'
Assert-True (-not [bool]$liquidEmptyMethod.Invoke($null, @($roBottle, $probePartKeys))) 'read-only LiquidIsEmpty returns false when any component is positive'
Assert-True ($roBottle.modifiedState.dict.Count -eq 2 -and $roBottle.modifiedState.dict['PROBE_WATER_CURRENT_PART'].valueInt -eq 75) 'read-only liquid checks preserve exact tag dictionary keys and values'
$roBox = New-ProbeItem
$lcTag = [TagState]::new('LOCKED_CONTAINER_TAG', 'Locked')
$lcTag.valueEnabled = $true
$roBox.modifiedState.dict.Add('LOCKED_CONTAINER_TAG', $lcTag)
Assert-True (-not [bool]$lockedIsLockedMethod.Invoke($null, @($roBox))) 'LockedContainer.IsLocked returns false when LOCK_STATUS is missing'
Assert-True ($roBox.modifiedState.dict.Count -eq 1) 'LockedContainer.IsLocked does not insert missing LOCK_STATUS tag'

# Sub-milliliter container (pipette): impurities < 50 uL are kept when percentage >= 0.005%, while >= 1 mL keeps MinVisibleParts.
$liquidQueriesType = $candidate.GetType('ItemDetails.LiquidQueries', $true)
$waterResultType = $candidate.GetType('ItemDetails.WaterInfo+Result', $true)
$snapshotMethod = $liquidQueriesType.GetMethod('Snapshot', $static)
$nonPubInst = [Reflection.BindingFlags]'NonPublic,Instance'
$pipetteProbe = New-ProbeItem
$pipetteProbe.identifier = 'pipette'
$capTag = [TagState]::new('LIQUID_CONTAINER_CAPACITY', 'Cap')
$capTag.valueEnabled = $true
$capTag.valueInt = 100
$pipetteProbe.modifiedState.dict.Add('LIQUID_CONTAINER_CAPACITY', $capTag)
$rawPipette = [System.Activator]::CreateInstance($waterResultType, $true)
$waterResultType.GetField('HasData', $nonPubInst).SetValue($rawPipette, $true)
$waterResultType.GetField('TotalParts', $nonPubInst).SetValue($rawPipette, 100)
$waterResultType.GetField('WaterParts', $nonPubInst).SetValue($rawPipette, 60)
$waterResultType.GetField('WaterName', $nonPubInst).SetValue($rawPipette, 'Water')
$impuritiesList = $waterResultType.GetField('Impurities', $nonPubInst).GetValue($rawPipette)
$impuritiesList.Add([ValueTuple[string,int,string]]::new('Heavy metal', 40, 'heavy_metal'))
$pipetteSnap = $snapshotMethod.Invoke($null, @($rawPipette, $pipetteProbe))
$snapType = $pipetteSnap.GetType()
$hiddenProp = $snapType.GetProperty('HiddenComponents', $nonPubInst)
$compsProp = $snapType.GetProperty('Components', $nonPubInst)
Assert-True ($hiddenProp.GetValue($pipetteSnap) -eq 0 -and $compsProp.GetValue($pipetteSnap).Count -eq 2) 'sub-milliliter pipette keeps impurities below 50 uL when percentage is visible'
$capTag.valueInt = 1000
$bottleSnap = $snapshotMethod.Invoke($null, @($rawPipette, $pipetteProbe))
Assert-True ($hiddenProp.GetValue($bottleSnap) -eq 1 -and $compsProp.GetValue($bottleSnap).Count -eq 1) '1 mL and larger containers keep the 50 uL MinVisibleParts cutoff'

# 1.0.1+ deconstructor & recycler vanilla capacity/yield line folding into module rows.
$foldType = $candidate.GetType('ItemDetails.MachineStatFold', $true)
$foldCapture = $foldType.GetMethod('Capture', $static)
$foldTake = $foldType.GetMethod('Take', $static)
function New-MachineProbe([string]$Id, [bool]$HasModule, [int]$PerfBonus, [int]$QualBonus) {
    $m = New-ProbeItem
    $m.identifier = $Id
    $machTag = [TagState]::new('machinery', 'Machinery')
    $machTag.valueEnabled = $true
    $m.modifiedState.dict.Add('machinery', $machTag)
    $modTag = [TagState]::new('IS_RECEIVING_BONUS_FROM_MODULE_BOOL', 'Module')
    $modTag.valueEnabled = $true
    $modTag.valueBool = $HasModule
    $m.modifiedState.dict.Add('IS_RECEIVING_BONUS_FROM_MODULE_BOOL', $modTag)
    if ($PerfBonus -ne 0) {
        $pTag = [TagState]::new('TOTAL_PERCENTAGE_PERFORMANCE_BONUS_INT', 'Perf')
        $pTag.valueEnabled = $true
        $pTag.valueInt = $PerfBonus
        $m.modifiedState.dict.Add('TOTAL_PERCENTAGE_PERFORMANCE_BONUS_INT', $pTag)
    }
    if ($QualBonus -ne 0) {
        $qTag = [TagState]::new('TOTAL_PERCENTAGE_QUALITY_BONUS_INT', 'Qual')
        $qTag.valueEnabled = $true
        $qTag.valueInt = $QualBonus
        $m.modifiedState.dict.Add('TOTAL_PERCENTAGE_QUALITY_BONUS_INT', $qTag)
    }
    return $m
}
$foldBuilder = [RichTextBuilder]::new(40)
$deconActive = New-MachineProbe 'deconstructor' $true 25 30
Assert-True ([bool]$foldCapture.Invoke($null, @($foldBuilder, 'Deconstruction Capacity: 20 Parts per night', $deconActive))) 'deconstructor captures capacity line when perf bonus is non-zero'
Assert-True ([bool]$foldCapture.Invoke($null, @($foldBuilder, 'Material Yield: 115%', $deconActive))) 'deconstructor captures yield line when qual bonus is non-zero'
$otherDecon = New-MachineProbe 'deconstructor' $true 25 30
Assert-True ($null -eq $foldTake.Invoke($null, @($foldBuilder, $otherDecon, [char]'p'))) 'Take rejects mismatched item on reused builder and prevents cross-item leak'
Assert-True ([bool]$foldCapture.Invoke($null, @($foldBuilder, 'Deconstruction Capacity: 20 Parts per night', $deconActive))) 'deconstructor re-captures capacity line cleanly'
Assert-True ([bool]$foldCapture.Invoke($null, @($foldBuilder, 'Material Yield: 115%', $deconActive))) 'deconstructor re-captures yield line cleanly'
Assert-True ($foldTake.Invoke($null, @($foldBuilder, $deconActive, [char]'p')) -eq 'Deconstruction Capacity: 20 Parts per night') 'deconstructor Take(p) returns captured capacity line'
Assert-True ($null -eq $foldTake.Invoke($null, @($foldBuilder, $deconActive, [char]'p'))) 'deconstructor Take(p) clears after read'
Assert-True ($foldTake.Invoke($null, @($foldBuilder, $deconActive, [char]'q')) -eq 'Material Yield: 115%') 'deconstructor Take(q) returns captured yield line'

# Real Capture -> ModuleEffectAnnotation.TryApply integration & third-party RegisterMachineEffects coexistence.
$modAnnType = $candidate.GetType('ItemDetails.ModuleEffectAnnotation', $true)
$captureFolded = $modAnnType.GetMethod('CaptureFoldedStat', $static)
$tryApply = $modAnnType.GetMethod('TryApply', $static)
$locCodeProp = $candidate.GetType('ItemDetails.Loc', $true).GetProperty('Code', $static)
$fLocale = $modAnnType.GetField('_locale', $static)
$fPerf = $modAnnType.GetField('_perf', $static)
$fEff = $modAnnType.GetField('_eff', $static)
$fQual = $modAnnType.GetField('_qual', $static)
$prevLocale = $fLocale.GetValue($null); $prevPerf = $fPerf.GetValue($null); $prevEff = $fEff.GetValue($null); $prevQual = $fQual.GetValue($null)
$clientType = $candidate.GetType('ItemDetails.Integration.ItemDetailsClient', $true)
$displaySlot = [string]$clientType.GetField('SectionDisplay', [Reflection.BindingFlags]'Public,NonPublic,Static').GetValue($null)
$runTupleType = [System.ValueTuple`7].MakeGenericType([string], [string], [RenderHandler+ColorPalette], [float], [int], [RenderHandler+ColorPalette], [string])
$runsType = [System.Collections.Generic.IReadOnlyList`1].MakeGenericType($runTupleType)
$fieldsType = [System.Collections.Generic.IReadOnlyDictionary`2].MakeGenericType([string], [object])
$displayDelegateType = [System.Func`6].MakeGenericType([GameItem], [RichTextBuilder], [string], $runsType, $fieldsType, [bool])
$capturedEffect = [ref]$null
$claimDisplay = [System.Management.Automation.LanguagePrimitives]::ConvertTo({
    param($it, $b, $secId, $runs, $fields)
    if ($secId -eq 'machine-effect' -and $fields.ContainsKey('effectText')) {
        $capturedEffect.Value = [string]$fields['effectText']
    }
    return $true
}, $displayDelegateType)
$prevDisplay = [AppDomain]::CurrentDomain.GetData($displaySlot)
try {
    [AppDomain]::CurrentDomain.SetData($displaySlot, $claimDisplay)
    $fLocale.SetValue($null, [string]$locCodeProp.GetValue($null))
    $fPerf.SetValue($null, 'Performance')
    $fEff.SetValue($null, 'Efficiency')
    $fQual.SetValue($null, 'Quality')
    $liveBuilder = [RichTextBuilder]::new(40)
    Assert-True ([bool]$captureFolded.Invoke($null, @($liveBuilder, 'Deconstruction Capacity: 20 Parts per night', $deconActive))) 'CaptureFoldedStat captures deconstructor capacity before module row'
    $capturedEffect.Value = $null
    [object[]]$applyArgs = @('-Performance: +25%', $liveBuilder, [RenderHandler+ColorPalette]::LightGreen, $deconActive)
    Assert-True ([bool]$tryApply.Invoke($null, $applyArgs)) 'TryApply handles module performance row for deconstructor'
    Assert-True ($capturedEffect.Value -eq 'Deconstruction Capacity: 20 Parts per night') 'Capture -> TryApply emits captured capacity text as machine-effect note'

    # Third-party RegisterMachineEffects on deconstructor must not swallow vanilla capacity line and still emits custom note.
    $machineProviderType = $candidate.GetType('ItemDetails.ItemDetailsMachineEffectProvider', $true)
    $registerMachine = $candidate.GetType('ItemDetails.ItemDetailsApi', $true).GetMethod('RegisterMachineEffects', [type[]]@([string], $machineProviderType))
    $customProvider = [System.Management.Automation.LanguagePrimitives]::ConvertTo({ param($m, $s) 'Custom note' }, $machineProviderType)
    $machineReg = $registerMachine.Invoke($null, @('deconstructor', $customProvider))
    try {
        Assert-True (-not [bool]$captureFolded.Invoke($null, @($liveBuilder, 'Deconstruction Capacity: 20 Parts per night', $deconActive))) 'third-party RegisterMachineEffects preserves vanilla capacity line without folding'
        $capturedEffect.Value = $null
        [object[]]$applyArgs2 = @('-Performance: +25%', $liveBuilder, [RenderHandler+ColorPalette]::LightGreen, $deconActive)
        Assert-True ([bool]$tryApply.Invoke($null, $applyArgs2)) 'TryApply handles module performance row with third-party provider'
        Assert-True ($capturedEffect.Value -eq 'Custom note') 'third-party RegisterMachineEffects emits its own note without losing vanilla line'
    }
    finally { $machineReg.Dispose() }
}
finally {
    [AppDomain]::CurrentDomain.SetData($displaySlot, $prevDisplay)
    $fLocale.SetValue($null, $prevLocale); $fPerf.SetValue($null, $prevPerf); $fEff.SetValue($null, $prevEff); $fQual.SetValue($null, $prevQual)
}

$deconNoQual = New-MachineProbe 'deconstructor' $true 25 0
Assert-True (-not [bool]$foldCapture.Invoke($null, @($foldBuilder, 'Material Yield: 100%', $deconNoQual))) 'deconstructor keeps yield line visible when qual bonus is zero'
$deconNoMod = New-MachineProbe 'deconstructor' $false 25 30
Assert-True (-not [bool]$foldCapture.Invoke($null, @($foldBuilder, 'Deconstruction Capacity: 20 Parts per night', $deconNoMod))) 'deconstructor keeps capacity line visible without module bonus'

$recActive = New-MachineProbe 'recycler' $true 50 25
Assert-True ([bool]$foldCapture.Invoke($null, @($foldBuilder, 'Recycling Capacity: 6 Items per night', $recActive))) 'recycler captures capacity line when perf bonus is non-zero'
Assert-True ([bool]$foldCapture.Invoke($null, @($foldBuilder, 'Yield Bonus: +25%', $recActive))) 'recycler captures positive signed yield bonus'
Assert-True (-not [bool]$foldCapture.Invoke($null, @($foldBuilder, 'Items Recycled (Last Night): 3', $recActive))) 'recycler leaves unrelated last-night count line alone'
Assert-True ($foldTake.Invoke($null, @($foldBuilder, $recActive, [char]'p')) -eq 'Recycling Capacity: 6 Items per night') 'recycler Take(p) returns capacity line'
Assert-True ($foldTake.Invoke($null, @($foldBuilder, $recActive, [char]'q')) -eq 'Yield Bonus: +25%') 'recycler Take(q) returns positive yield bonus'
$recNeg = New-MachineProbe 'recycler' $true 0 -10
Assert-True ([bool]$foldCapture.Invoke($null, @($foldBuilder, 'Yield Bonus: -10%', $recNeg))) 'recycler captures negative signed yield bonus'
Assert-True ($foldTake.Invoke($null, @($foldBuilder, $recNeg, [char]'q')) -eq 'Yield Bonus: -10%') 'recycler Take(q) returns negative yield bonus'
$furnaceProbe = New-MachineProbe 'furnace' $true 25 30
Assert-True (-not [bool]$foldCapture.Invoke($null, @($foldBuilder, 'Material Yield: 115%', $furnaceProbe))) 'non-target machine never folds lines'

# An exhausted installed filter must not hide changes to replacement-filter candidates.
$waterAdvice = $candidate.GetType('ItemDetails.WaterAdvice', $true)
$simulationSignature = $waterAdvice.GetMethod('TryFilterSignature', $static)
$reportType = $candidate.GetType('ItemDetails.PurifySources+Report', $true)
$report = [System.Activator]::CreateInstance($reportType, $true)
$instance = [System.Reflection.BindingFlags]'NonPublic, Instance'
$replacementSignature = $reportType.GetField('FiltersSignature', $instance)
function Read-FilterKey($Installed) {
    [object[]]$arguments = @($report, $Installed, 123L)
    if (-not $simulationSignature.Invoke($null, $arguments)) { throw 'Filter signature could not read the fixture.' }
    return $arguments[2]
}
$installed = New-ProbeItem
$installed.modifiedState.dict.Add('DURABILITY_TAG', [TagState]::new('DURABILITY_TAG', 'Durability'))
$replacementSignature.SetValue($report, 222L)
$emptyKey = Read-FilterKey $installed
$replacementSignature.SetValue($report, 333L)
Assert-True ($emptyKey -ne (Read-FilterKey $installed)) 'exhausted installed filter includes replacement state in water cache key'
$installed.modifiedState.dict['DURABILITY_TAG'].valueInt = 400
$healthyKey = Read-FilterKey $installed
$replacementSignature.SetValue($report, 444L)
Assert-True ($healthyKey -eq (Read-FilterKey $installed)) 'usable installed filter does not depend on unused replacements'
$installed.modifiedState.dict['DURABILITY_TAG'].valueInt = 0
Assert-True ($healthyKey -ne (Read-FilterKey $installed)) 'installed filter exhaustion invalidates the filter selection key'

$usableFilter = $candidate.GetType('ItemDetails.PurifySources', $true).GetMethod('IsUsableFilter', $static)
function Test-UsableFilter($Filter) { return [bool]$usableFilter.Invoke($null, [object[]]@(,$Filter)) }
Assert-True (-not (Test-UsableFilter $null)) 'missing installed filter allows replacement candidates'
Assert-True (-not (Test-UsableFilter $installed)) 'zero-durability installed filter allows replacement candidates'
$installed.modifiedState.dict['DURABILITY_TAG'].valueInt = -1
Assert-True (-not (Test-UsableFilter $installed)) 'negative durability is not a usable filter'
$installed.modifiedState.dict['DURABILITY_TAG'].valueInt = 1
Assert-True (Test-UsableFilter $installed) 'partly worn installed filter still takes priority'
$withoutDurability = New-ProbeItem
Assert-True (-not (Test-UsableFilter $withoutDurability)) 'unknown ordinary-filter durability is not assumed usable'
Assert-True ($withoutDurability.modifiedState.dict.Count -eq 0) 'filter eligibility does not insert missing durability tags'
$withoutDurability.identifier = 'uv_filter'
Assert-True (Test-UsableFilter $withoutDurability) 'UV filter works without a durability tag'

# Public tooltip takeover: composable sections, native MOD_ID_TAG matching, duplicate rejection,
# restoration on Dispose, and the contents-only convenience API.
function Set-SourceModId($Item, [string]$ModId) {
    $sourceTag = [TagState]::new('MOD_ID_TAG', 'Mod ID')
    $sourceTag.valueEnabled = $true
    $sourceTag.valueString = $ModId
    $Item.modifiedState.dict['MOD_ID_TAG'] = $sourceTag
}
$api = $candidate.GetType('ItemDetails.ItemDetailsApi', $true)
$sectionType = $candidate.GetType('ItemDetails.ItemDetailsTooltipSection', $true)
$publicStatic = [System.Reflection.BindingFlags]'Public, Static'
$registerTooltip = $api.GetMethod('RegisterTooltipDisplay', [type[]]@([string], $sectionType))
$registerContents = $api.GetMethod('RegisterContentsDisplay', $publicStatic)
Assert-True ($null -ne $registerTooltip) 'RegisterTooltipDisplay is public'
Assert-True ($sectionType.IsDefined([System.FlagsAttribute], $false)) 'tooltip sections are composable flags'
$parameters = $registerTooltip.GetParameters()
$signatureOk = $parameters.Count -eq 2 -and $parameters[0].ParameterType -eq [string]
$signatureOk = $signatureOk -and $parameters[1].ParameterType -eq $sectionType
$signatureOk = $signatureOk -and $registerTooltip.ReturnType -eq [System.IDisposable]
Assert-True $signatureOk 'RegisterTooltipDisplay has the promised signature'
$handlesTooltip = $candidate.GetType('ItemDetails.ThirdPartyProviders', $true).GetMethod('HandlesTooltip', $static)
$contents = [System.Enum]::Parse($sectionType, 'Contents')
$liquid = [System.Enum]::Parse($sectionType, 'LiquidAnalysis')
$authenticity = [System.Enum]::Parse($sectionType, 'Authenticity')
$combined = [System.Enum]::Parse($sectionType, 'Contents, LiquidAnalysis')
$contentsItem = New-ProbeItem
Set-SourceModId $contentsItem 'offline_contents_mod'
Assert-True (-not [bool]$handlesTooltip.Invoke($null, @($contentsItem, $contents))) 'tooltip display is unchanged before registration'
$tooltipRegistration = $registerTooltip.Invoke($null, @(' offline_contents_mod ', $combined))
try {
    Assert-True ([bool]$handlesTooltip.Invoke($null, @($contentsItem, $contents))) 'combined registration includes contents'
    Assert-True ([bool]$handlesTooltip.Invoke($null, @($contentsItem, $liquid))) 'combined registration includes liquid analysis'
    Assert-True (-not [bool]$handlesTooltip.Invoke($null, @($contentsItem, $authenticity))) 'unselected sections remain visible'
    $otherItem = New-ProbeItem
    Set-SourceModId $otherItem 'other_mod'
    Assert-True (-not [bool]$handlesTooltip.Invoke($null, @($otherItem, $contents))) 'tooltip takeover does not affect other mods'
    $duplicateRejected = $false
    try { $registerTooltip.Invoke($null, @('offline_contents_mod', $combined)) | Out-Null }
    catch {
        for ($ex = $_.Exception; $null -ne $ex; $ex = $ex.InnerException) {
            if ($ex -is [System.InvalidOperationException]) { $duplicateRejected = $true; break }
        }
    }
    Assert-True $duplicateRejected 'duplicate tooltip registration is rejected'
}
finally { $tooltipRegistration.Dispose() }
Assert-True (-not [bool]$handlesTooltip.Invoke($null, @($contentsItem, $contents))) 'disposing restores tooltip display'
$tooltipRegistration.Dispose()
Assert-True (-not [bool]$handlesTooltip.Invoke($null, @($contentsItem, $liquid))) 'tooltip registration disposal is idempotent'

$contentsRegistration = $registerContents.Invoke($null, @('offline_contents_mod'))
try {
    Assert-True ([bool]$handlesTooltip.Invoke($null, @($contentsItem, $contents))) 'contents convenience API suppresses contents'
    Assert-True (-not [bool]$handlesTooltip.Invoke($null, @($contentsItem, $liquid))) 'contents convenience API selects no other section'
}
finally { $contentsRegistration.Dispose() }
Assert-True (-not [bool]$handlesTooltip.Invoke($null, @($contentsItem, $contents))) 'contents convenience disposal restores display'

# Per-item takeover: ignores the source mod, several registrations combine,
# a throwing callback only loses its own part, and Dispose restores.
$itemFunc = [System.Func`2].MakeGenericType([GameItem], $sectionType)
$registerItemTooltip = $api.GetMethod('RegisterTooltipDisplay', [type[]]@($itemFunc))
Assert-True ($null -ne $registerItemTooltip) 'per-item RegisterTooltipDisplay is public'
function New-ItemTakeover([scriptblock]$Body) { [System.Management.Automation.LanguagePrimitives]::ConvertTo($Body, $itemFunc) }
$none = [System.Enum]::Parse($sectionType, 'None')
$ownedItem = New-ProbeItem
$contentsTakeover = New-ItemTakeover { param($it) if ([object]::ReferenceEquals($it, $ownedItem)) { $contents } else { $none } }
$liquidTakeover = New-ItemTakeover { param($it) if ([object]::ReferenceEquals($it, $ownedItem)) { $liquid } else { $none } }
$throwingTakeover = New-ItemTakeover { param($it) throw 'takeover failed' }
$itemRegistrations = @(
    $registerItemTooltip.Invoke($null, @($contentsTakeover)),
    $registerItemTooltip.Invoke($null, @($liquidTakeover)),
    $registerItemTooltip.Invoke($null, @($throwingTakeover)))
try {
    Assert-True ([bool]$handlesTooltip.Invoke($null, @($ownedItem, $contents))) 'per-item takeover covers its item'
    Assert-True ([bool]$handlesTooltip.Invoke($null, @($ownedItem, $liquid))) 'per-item registrations combine'
    Assert-True (-not [bool]$handlesTooltip.Invoke($null, @($ownedItem, $authenticity))) 'per-item takeover selects nothing else'
    Assert-True (-not [bool]$handlesTooltip.Invoke($null, @($contentsItem, $contents))) 'per-item takeover leaves other items alone'
}
finally { foreach ($r in $itemRegistrations) { $r.Dispose() } }
Assert-True (-not [bool]$handlesTooltip.Invoke($null, @($ownedItem, $contents))) 'disposing per-item takeover restores display'

# External tooltip anchors: fixed and dynamic public overloads, duplicate rejection,
# null/exception fallback, and restoration after Dispose.
$anchorOverloads = @($api.GetMethods($publicStatic) | Where-Object Name -eq 'RegisterTooltipAnchor')
Assert-True ($anchorOverloads.Count -eq 2) 'RegisterTooltipAnchor has fixed and dynamic overloads'
$providerType = [System.Func[UnityEngine.RectTransform]]
$registerAnchor = $anchorOverloads | Where-Object { $_.GetParameters()[0].ParameterType -eq $providerType }
Assert-True ($null -ne $registerAnchor) 'dynamic tooltip anchor registration is public'
$resolveAnchor = $candidate.GetType('ItemDetails.TypeBadge', $true).GetMethod('ResolveTooltipAnchor', $static)
Assert-True ($null -eq $resolveAnchor.Invoke($null, @($null))) 'badge uses no external anchor before registration'
$anchorProvider = [System.Func[UnityEngine.RectTransform]] { $null }
$anchorRegistration = $registerAnchor.Invoke($null, @($anchorProvider))
try {
    Assert-True ($null -eq $resolveAnchor.Invoke($null, @($null))) 'null dynamic anchor falls back to the native tooltip'
    $duplicateAnchorRejected = $false
    try { $registerAnchor.Invoke($null, @($anchorProvider)) | Out-Null }
    catch {
        for ($ex = $_.Exception; $null -ne $ex; $ex = $ex.InnerException) {
            if ($ex -is [System.InvalidOperationException]) { $duplicateAnchorRejected = $true; break }
        }
    }
    Assert-True $duplicateAnchorRejected 'duplicate tooltip anchor registration is rejected'
}
finally { $anchorRegistration.Dispose() }
Assert-True ($null -eq $resolveAnchor.Invoke($null, @($null))) 'disposing restores native tooltip anchoring'
$throwingProvider = [System.Func[UnityEngine.RectTransform]] { throw [System.InvalidOperationException]::new('probe') }
$anchorRegistration = $registerAnchor.Invoke($null, @($throwingProvider))
try {
    Assert-True ($null -eq $resolveAnchor.Invoke($null, @($null))) 'anchor provider exceptions fall back to the native tooltip'
}
finally { $anchorRegistration.Dispose() }
