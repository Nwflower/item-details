#Requires -Version 7.4
param([Parameter(Mandatory)][string]$GameDir, [switch]$Update)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$managed = Join-Path $GameDir 'Probably Stolen_Data/Managed'
$refs = @('Assembly-CSharp.dll', 'UnityEngine.CoreModule.dll', 'UnityEngine.UI.dll', 'Unity.TextMeshPro.dll',
    'Unity.ResourceManager.dll', 'Unity.Localization.dll', '0Harmony.dll') | ForEach-Object {
    $path = Join-Path $managed $_
    [void][Reflection.Assembly]::LoadFrom($path)
    $path
}
# Compile a separate consumer assembly using only game/framework references.
$source = Get-Content (Join-Path $repo 'sdk/ItemDetailsClient.cs') -Raw
$source += @'

public static class ReplayProbe
{
    public static IDisposable Watch() => ItemDetailsClient.WatchTooltipSections();
    public static IDisposable ClaimAll() =>
        ItemDetailsClient.RegisterTooltipSections((item, builder, section) => true);
    public static bool SectionAvailable() => ItemDetailsClient.SectionProtocolAvailable;
    public static bool LiquidAvailable() => ItemDetailsClient.LiquidProtocolAvailable;
    public static string Ids(RichTextBuilder builder) =>
        ItemDetailsClient.TryGetTooltipSections(builder, out var sections)
            ? string.Join(",", System.Linq.Enumerable.Select(sections, s => s.Id)) : "";
    public static string Runs(RichTextBuilder builder)
    {
        if (!ItemDetailsClient.TryGetTooltipSections(builder, out var sections)) return "";
        var sb = new System.Text.StringBuilder();
        foreach (var s in sections)
        {
            sb.Append(s.Id).Append('|');
            foreach (var f in s.Fields) sb.Append(f.Key).Append('=').Append(f.Value).Append(';');
            foreach (var r in s.Runs) sb.Append(r.Kind).Append(':').Append(r.Text).Append(':').Append(r.Color).Append(';');
        }
        return sb.ToString();
    }
    // 契约样例：区块 id、group 字段、其余字段（按名字排序）与每段 run 的形状。
    // 数字一律按不变文化格式化，跨机器与区域设置可比。
    // 字段值只写形状：标量按不变文化格式化，集合等复杂值只记类型名，读法由 SDK 的类型化访问器负责。
    private static string Fmt(object v)
    {
        if (v == null) return "null";
        if (v is string s) return s;
        if (v is bool b) return b ? "true" : "false";
        if (v is System.IFormattable f) return f.ToString(null, System.Globalization.CultureInfo.InvariantCulture);
        return "<" + v.GetType().Name + ">";
    }
    public static string Canonical(RichTextBuilder builder)
    {
        if (!ItemDetailsClient.TryGetTooltipSections(builder, out var sections)) return "";
        var sb = new System.Text.StringBuilder();
        foreach (var s in sections)
        {
            var keys = new System.Collections.Generic.List<string>();
            foreach (var f in s.Fields) keys.Add(f.Key);
            keys.Sort(string.CompareOrdinal);
            sb.Append(s.Id).Append('|');
            foreach (var k in keys) sb.Append(k).Append('=').Append(Fmt(s.Fields[k])).Append(';');
            sb.Append('|');
            foreach (var r in s.Runs)
                sb.Append(r.Kind).Append(':').Append(r.Text).Append(':').Append(r.Color).Append(':')
                  .Append(r.Ratio.ToString("0.###", System.Globalization.CultureInfo.InvariantCulture)).Append(':')
                  .Append(r.Length).Append(':').Append(r.Background).Append(':').Append(r.Tail).Append(';');
            sb.Append('\n');
        }
        return sb.ToString();
    }
    public static bool UsesStableIds(RichTextBuilder builder) =>
        Ids(builder) == TooltipSectionIds.MachineSpeed + "," + TooltipSectionIds.Appraisal;
}
'@
Add-Type -TypeDefinition $source -ReferencedAssemblies ($refs + @(Get-ChildItem "$PSHOME/ref/*.dll" | ForEach-Object FullName))
function Check([bool]$condition, [string]$name) {
    if (!$condition) { throw "FAIL $name" }
    Write-Output "PASS $name"
}
$probe = [ItemDetails.Integration.ReplayProbe]
$provider = [Reflection.Assembly]::LoadFrom((Join-Path $repo 'bin/Release/netstandard2.1/ItemDetails.dll'))
$flags = [Reflection.BindingFlags]'NonPublic,Static'
$sectionApi = $provider.GetType('ItemDetails.TooltipSections')
$tp = $provider.GetType('ItemDetails.TooltipPipeline')
$writerType = $provider.GetType('ItemDetails.TooltipSections+Writer')
$rw = [Reflection.BindingFlags]'NonPublic,Instance'
$entryType = $provider.GetType('ItemDetails.ModEntry')
$entryObject = [Activator]::CreateInstance($entryType)
$breakdown = $provider.GetType('ItemDetails.ValueBreakdown')

$item = [Runtime.CompilerServices.RuntimeHelpers]::GetUninitializedObject([GameItemElement])
$item.modifiedState = [TagSystem]::new()
foreach ($pair in @(@('BASE_PROCESSING_SPEED_TAG',6),@('CURRENT_PROCESSING_SPEED_TAG',8),@('APPRAISAL_ITEM',1))) {
    $tag = [TagState]::new($pair[0],$pair[0])
    $tag.valueEnabled = $true
    $tag.valueInt = $pair[1]
    $item.modifiedState.dict.Add($pair[0],$tag)
}
$tp.GetField('_current',$flags).SetValue($null,$item)
$handTags = @{HAND_MATERIAL='CARBON_COMPOSITE';HAND_INTERFACE='NEURAL';HAND_CONDITION='NONE';HAND_ADDON_ARMORED='ARMORED';HAND_ADDON_BLADED='BLADED'}
$hand = $breakdown.GetMethod('ComputeHand',$flags).Invoke($null,@([Func[string,string]]{param($key) if ($handTags.ContainsKey($key)) { return $handTags[$key] } return $null}))
$breakdown.GetField('_memoResult',$flags).SetValue($null,$hand)
$breakdown.GetField('_memoItem',$flags).SetValue($null,$item)

function Render-All([int]$build) {
    $tp.GetField('_buildId',$flags).SetValue($null,$build)
    $breakdown.GetField('_memoBuild',$flags).SetValue($null,$build)
    $b = [RichTextBuilder]::new(40)
    [void]$provider.GetType('ItemDetails.MachineSpeedLine').GetMethod('Write',$flags).Invoke($null,@($b,$item,'Speed:'))
    $wr = [Activator]::CreateInstance($writerType,$rw,$null,@($b,$item,'value'),$null)
    [void]$entryType.GetMethod('TryAppendValue',$rw).Invoke($entryObject,@($wr,$item))
    [void]$writerType.GetMethod('Finish',$rw).Invoke($wr,@($false))
    return $b
}

function Render-Stage([GameItem]$animal) {
    $builder = [RichTextBuilder]::new(40)
    $writer = [Activator]::CreateInstance($writerType,$rw,$null,@($builder,$animal,'stage-progress','condition'),$null)
    $append = $provider.GetType('ItemDetails.AnimalStageProgress').GetMethod('Append',$flags)
    if ($append.Invoke($null,@($writer,$animal))) {
        [void]$writerType.GetMethod('Finish',$rw).Invoke($writer,@($false))
    }
    return $builder
}

$sectionApi.GetMethod('Enable',$flags).Invoke($null,@())
$watch = $probe::Watch()
$claim = $probe::ClaimAll()
try {
    Check ($probe::SectionAvailable()) 'section protocol advertised after enable'
    # Watch fills snapshots; claim keeps the offline host away from native Add.
    $first = Render-All 1
    $second = Render-All 2
    Check ($probe::Runs($first) -eq $probe::Runs($second)) 'section snapshots are deterministic across builds'
    Check ($probe::UsesStableIds($first)) "emitted ids match the SDK constants (actual: $($probe::Ids($first)))"
    Check ($probe::Runs($first).Contains('basePerDay=6') -and $probe::Runs($first).Contains('currentPerDay=8')) 'machine speed fields survive into the snapshot'
    Check ($probe::Runs($first).Contains('total=500')) 'appraisal total survives into the snapshot'

    $animal = [Runtime.CompilerServices.RuntimeHelpers]::GetUninitializedObject([GameItemElement])
    $animal.modifiedState = [TagSystem]::new()
    $marker = [TagState]::new('ANIMAL_ITEM_TAG','ANIMAL_ITEM_TAG')
    $marker.valueEnabled = $true
    $animal.modifiedState.dict.Add($marker.identifier,$marker)
    $species = [TagState]::new('ANIMAL_SPECIES_TAG','ANIMAL_SPECIES_TAG')
    $species.valueEnabled = $true
    $species.valueString = [AnimalSpecies]::Rat.speciesID
    $animal.modifiedState.dict.Add($species.identifier,$species)
    $stage = Render-Stage $animal
    $stageSnapshot = $probe::Canonical($stage)
    Check ($stageSnapshot.Contains('nextStage=Juvenile;remainingAgeDays=1;')) 'newborn rat uses day zero'
    Check ($animal.modifiedState.dict.Count -eq 2) 'stage progress does not insert age or status tags'

    $animalGenes = $provider.GetType('ItemDetails.AnimalGenes')
    $nativeTooltip = [HusbandryHelper].GetMethod('CreateItemTooltip', [type[]]@([RichTextBuilder], [GameItem]))
    $generator = $null
    $original = [HarmonyLib.PatchProcessor]::GetOriginalInstructions($nativeTooltip, [ref]$generator)
    $rewritten = @($animalGenes.GetMethod('ReplaceStatBlock',$flags).Invoke($null,[object[]](,$original)))
    Check ($rewritten.Count -eq $original.Count + 3) 'animal genes reuse the branch around the native stat block'
    $branch = $rewritten | Where-Object { $_.opcode -eq [Reflection.Emit.OpCodes]::Call -and $_.operand.Name -eq 'ShowVanillaStats' }
    Check ($branch.Count -eq 1) 'animal tooltip has exactly one gene table entry point'

    $rank = $animalGenes.GetMethod('Grade',$flags)
    foreach ($case in @(
        @(1.277,$true,'S'), @(1.276,$true,'A'), @(1.113,$true,'A'), @(1.112,$true,'B'),
        @(0.948,$true,'B'), @(0.947,$true,'C'), @(0.723,$false,'S'), @(0.724,$false,'A'),
        @(0.887,$false,'A'), @(0.888,$false,'B'), @(1.052,$false,'B'), @(1.053,$false,'C')
    )) {
        $actual = $rank.Invoke($null,@([single]($case[0]),[single]1,$case[1]))
        Check ($actual -eq $case[2]) "allele grade near spawn percentile cutoff: $($case[0]), higher=$($case[1])"
    }
    foreach ($id in [AnimalSpecies]::Rat.geneticTraitIDs) {
        $base = [AnimalSpecies]::Rat.geneticBaseValues[$id]
        foreach ($side in @('A','B')) {
            $key = $id + '_ALLELE_' + $side
            $allele = [TagState]::new($key,$key)
            $allele.valueEnabled = $true
            $allele.valueFloat = if ($id -eq 'ANIMAL_IMMUNITY_TAG') {
                if ($side -eq 'A') { $base * [single]1.05 } else { $base * [single]0.95 }
            } elseif ($id -eq 'ANIMAL_HUNGER_RATE_TAG' -and $side -eq 'B') {
                $base * 0.70
            } elseif ($side -eq 'A') { $base * 1.25 } else { $base * 0.75 }
            $animal.modifiedState.dict.Add($key,$allele)
        }
    }
    foreach ($pair in @(
        @('ANIMAL_GROWTH_RATE_TAG_BONUS',0.25), @('ANIMAL_GROWTH_RATE_TAG_BONUS_PERCENT',0.2),
        @('ANIMAL_MAX_HEALTH_TAG_BONUS',-15), @('ANIMAL_HUNGER_RATE_TAG_BONUS',-10),
        @('ANIMAL_IMMUNITY_TAG_BONUS',0.02), @('ANIMAL_FERTILITY_TAG',50), @('ANIMAL_CURRENT_FERTILITY_TAG',42)
    )) {
        $tag = [TagState]::new($pair[0],$pair[0])
        $tag.valueEnabled = $true
        $tag.valueFloat = [single]$pair[1]
        $animal.modifiedState.dict.Add($tag.identifier,$tag)
    }
    $animalInitialKeys = [Collections.Generic.HashSet[string]]::new([string[]]@($animal.modifiedState.dict.Keys), [StringComparer]::Ordinal)
    $storeField = [PlayerStore].GetField('instance',$flags)
    $previousStore = $storeField.GetValue($null)
    $store = [Runtime.CompilerServices.RuntimeHelpers]::GetUninitializedObject([PlayerStore])
    $storeField.SetValue($null,$store)
    $genesBuilder = [RichTextBuilder]::new(40)
    $writeGenes = $animalGenes.GetMethod('TryWrite',$flags)
    try {
        Check (!$writeGenes.Invoke($null,@($genesBuilder,$animal,[AnimalSpecies]::Rat))) 'scanner off retains native animal readout'
        $store.isGeneScannerScanning = $true
        Check ($writeGenes.Invoke($null,@($genesBuilder,$animal,[AnimalSpecies]::Rat))) 'scanner on emits the complete animal gene table'
        $genesSnapshot = $probe::Canonical($genesBuilder)
        Check ($genesSnapshot.Contains('Growth rate:LightCyan:0:0:0:;text:　1.5:Green:0:0:0:;text: (1):LightCyan:') -and
            $genesSnapshot.Contains('Max health:LightCyan:0:0:0:;text:　85:LightRed:0:0:0:;text: (100):LightCyan:') -and
            $genesSnapshot.Contains('Hunger rate:LightCyan:0:0:0:;text:　53.38:Green:0:0:0:;text: (63.38):LightCyan:')) 'only current values are colored for favorable and unfavorable modifiers'
        Check ($genesSnapshot.Contains('Immunity:LightCyan:0:0:0:;text:　30.02:LightCyan:0:0:0:;text: (30):LightCyan:') -and
            $genesSnapshot.Contains('Litter size:LightCyan:0:0:0:;text:　3:LightCyan:0:0:0:;text::LightCyan:0:0:0:;text:　3.75:Green') -and
            $genesSnapshot.Contains('Longevity:LightCyan:0:0:0:;text:　1:LightCyan:0:0:0:;text::LightCyan:0:0:0:;text:　1.25:Green')) 'current values within the vanilla threshold stay cyan and omit identical expressed text'
        Check ($genesSnapshot.Contains('Fertility:LightCyan:0:0:0:;text:　42%:LightRed:0:0:0:;text: (50%):LightCyan:')) 'fertility colors the actual mating value and shows the inherited percentage'
        Check ($genesSnapshot.Contains('　A:LightGreen') -and $genesSnapshot.Contains('　C:LightRed')) 'each allele grade has its own color'
        Check ($genesSnapshot.Contains('Hunger rate:LightCyan') -and $genesSnapshot.Contains('text:S:13938487')) 'lower hunger rate gets the better grade'
        Check ($genesSnapshot.Contains('text:　1.25:Green') -and $genesSnapshot.Contains('text:0.75:LightRed') -and
            $genesSnapshot.Contains('text:　81.25:LightRed') -and $genesSnapshot.Contains('text:45.5:Green')) 'allele values follow vanilla colors in both stat directions'
        Check ($genesSnapshot.Contains('text:　31.5:LightCyan') -and $genesSnapshot.Contains('text:28.5:LightCyan')) 'alleles on the vanilla five-percent boundaries remain cyan'
        # CurrentValue delegates to GeneticHelper.GetCurrentStat, which initializes missing *_BONUS / *_BONUS_PERCENT tags via GetTagReadonly.
        $unexpectedGeneTags = @($animal.modifiedState.dict.Keys | Where-Object { !$animalInitialKeys.Contains($_) -and $_ -notmatch '_BONUS(_PERCENT)?$' })
        Check ($unexpectedGeneTags.Count -eq 0) "animal gene preview only lets GetCurrentStat initialize bonus tags (unexpected: $($unexpectedGeneTags -join ','))"

        $fertility = $animal.modifiedState.dict['ANIMAL_CURRENT_FERTILITY_TAG']
        $fertility.valueFloat = [single]49.75
        $roundedBuilder = [RichTextBuilder]::new(40)
        Check ($writeGenes.Invoke($null,@($roundedBuilder,$animal,[AnimalSpecies]::Rat)) -and
            $probe::Canonical($roundedBuilder).Contains('text:　49.75%:LightCyan:0:0:0:;text: (50%):LightCyan:')) 'fertility stays cyan when rounded percentages match'
        $fertility.valueFloat = [single]42
        [void]$animal.modifiedState.dict.Remove($fertility.identifier)
        $legacyBuilder = [RichTextBuilder]::new(40)
        Check ($writeGenes.Invoke($null,@($legacyBuilder,$animal,[AnimalSpecies]::Rat)) -and
            $probe::Canonical($legacyBuilder).Contains('Fertility:LightCyan:0:0:0:;text:　50%:LightCyan:0:0:0:;text::LightCyan:0:0:0:;text:　62.5:Green') -and
            !$animal.modifiedState.dict.ContainsKey($fertility.identifier)) 'missing current fertility falls back to the effective genetic stat without inserting current fertility tag'
        $animal.modifiedState.dict.Add($fertility.identifier,$fertility)

        # 已拥有最优等位基因标金：4 只同种起染 S 级金色（13938487），3 只仍用原版对比色。
        # 离线没有原生时钟，AnimalGeneRecords.Refresh 直接降级返回，注入的分组缓存不会被覆盖。
        $records = $provider.GetType('ItemDetails.AnimalGeneRecords')
        $bySpecies = $records.GetField('BySpecies',$flags)
        $fb = [AnimalSpecies]::Rat.geneticBaseValues['ANIMAL_FERTILITY_TAG']
        $ratList = [Collections.Generic.List[GameItem]]::new()
        $ratList.Add($animal)
        foreach ($pair in @(@(1.10,0.80), @(1.20,0.60), @(0.90,1.24))) {
            $r = [Runtime.CompilerServices.RuntimeHelpers]::GetUninitializedObject([GameItemElement])
            $r.modifiedState = [TagSystem]::new()
            foreach ($id in [AnimalSpecies]::Rat.geneticTraitIDs) {
                foreach ($side in @('A','B')) {
                    $key = $id + '_ALLELE_' + $side
                    $t = [TagState]::new($key,$key)
                    $t.valueEnabled = $true
                    $t.valueFloat = $animal.modifiedState.dict[$key].valueFloat
                    $r.modifiedState.dict.Add($key,$t)
                }
            }
            $r.modifiedState.dict['ANIMAL_FERTILITY_TAG_ALLELE_A'].valueFloat = $fb * [single]$pair[0]
            $r.modifiedState.dict['ANIMAL_FERTILITY_TAG_ALLELE_B'].valueFloat = $fb * [single]$pair[1]
            $ratList.Add($r)
        }
        # readonly 静态字段不能 SetValue：取出现有字典实例，清空后注入（与生产代码 Clear 模式一致）。
        $cache = $bySpecies.GetValue($null)
        $cache.Clear()
        $cache.Add([AnimalSpecies]::Rat, $ratList)
        $goldTagCount = $animal.modifiedState.dict.Count
        $peerTagCounts = @($ratList[1..3] | ForEach-Object { $_.modifiedState.dict.Count })
        $goldBuilder = [RichTextBuilder]::new(40)
        Check ($writeGenes.Invoke($null,@($goldBuilder,$animal,[AnimalSpecies]::Rat))) 'owned-best gold: table still writes with four rats'
        $goldSnapshot = $probe::Canonical($goldBuilder)
        $fa = ($fb * [single]1.25).ToString('0.##', [Globalization.CultureInfo]::InvariantCulture)
        Check ($goldSnapshot.Contains("text:　$fa`:13938487")) 'owned-best allele takes the S-grade gold at four rats'
        # 越低越好的性状按最小值标金：饥饿率 B（0.70×基线）金，A（1.25×基线）仍原版红。
        $hb = [AnimalSpecies]::Rat.geneticBaseValues['ANIMAL_HUNGER_RATE_TAG']
        $hbBest = ($hb * [single]0.70).ToString('0.##', [Globalization.CultureInfo]::InvariantCulture)
        $hbWorst = ($hb * [single]1.25).ToString('0.##', [Globalization.CultureInfo]::InvariantCulture)
        Check ($goldSnapshot.Contains("text:$hbBest`:13938487") -and $goldSnapshot.Contains("text:　$hbWorst`:LightRed")) 'lower-is-better trait golds its minimum, not its maximum'
        $peersUnchanged = ($ratList[1].modifiedState.dict.Count -eq $peerTagCounts[0]) -and
            ($ratList[2].modifiedState.dict.Count -eq $peerTagCounts[1]) -and
            ($ratList[3].modifiedState.dict.Count -eq $peerTagCounts[2])
        Check ($animal.modifiedState.dict.Count -eq $goldTagCount -and $peersUnchanged) 'owned-best gold does not write tags'
        $ratList.RemoveAt(3)
        $plainBuilder = [RichTextBuilder]::new(40)
        Check ($writeGenes.Invoke($null,@($plainBuilder,$animal,[AnimalSpecies]::Rat))) 'owned-best gold: table still writes with three rats'
        $plainSnapshot = $probe::Canonical($plainBuilder)
        Check ($plainSnapshot.Contains("text:　$fa`:Green") -and -not $plainSnapshot.Contains("text:　$fa`:13938487") -and
            $plainSnapshot.Contains("text:$hbBest`:Green")) 'below four rats the alleles keep their vanilla colors'
        $records.GetMethod('Stop',$flags).Invoke($null, $null)

        $coin = [Runtime.CompilerServices.RuntimeHelpers]::GetUninitializedObject([GameItemElement])
        $coin.identifier = 'gamblers_coin'
        $health = [Runtime.CompilerServices.RuntimeHelpers]::GetUninitializedObject([HealthData])
        $health.luck = 15
        $health.liquidLuckDaysLeft = 2
        $store.healthData = $health
        $luck = $provider.GetType('ItemDetails.CoinLuck')
        $readLuck = $luck.GetMethod('Read',$flags)
        $effect = $readLuck.Invoke($null,@($health,[single]4))
        Check ($effect.Item1 -eq [HealthData]::GetLuck() -and $effect.Item4 -eq 75) 'coin shows the game total and active Liquid Luck bonus'

        $luckBuilder = [RichTextBuilder]::new(40)
        $luckWriter = [Activator]::CreateInstance($writerType,$rw,$null,@($luckBuilder,$coin,'coin-luck','lottery'),$null)
        $luck.GetMethod('Write',$flags).Invoke($null,@($luckWriter,$effect))
        [void]$writerType.GetMethod('Finish',$rw).Invoke($luckWriter,@($false))
        $coinSnapshot = $probe::Canonical($luckBuilder)
        Check ($coinSnapshot.Contains('Current luck: +90') -and $coinSnapshot.Contains('Liquid Luck: +75 (2 days left)') -and
            !$coinSnapshot.Contains('Carried coin:')) 'coin tooltip lists active sources and the remaining duration'

        $health.liquidLuckDaysLeft = 0
        $expired = $readLuck.Invoke($null,@($health,[single]4))
        Check ($expired.Item1 -eq 15 -and $expired.Item4 -eq 0) 'expiring Liquid Luck refreshes before the cache interval'

        # 电池物品能量行：有阵列充入时接管原版「能源状态」，写成 (40+2/100kJ)；无相邻阵列不接管。
        $batteryLine = $provider.GetType('ItemDetails.BatteryEnergyLine')
        $bat = [Runtime.CompilerServices.RuntimeHelpers]::GetUninitializedObject([GameItemElement])
        $bat.modifiedState = [TagSystem]::new()
        $batTag = [TagState]::new('power_source_item','power_source_item')
        $batTag.valueEnabled = $true
        $bat.modifiedState.dict.Add('power_source_item',$batTag)
        foreach ($pair in @(@('power_source_item_energy',40), @('power_source_item_max_energy',100), @('power_source_item_recharge',3))) {
            $t = [TagState]::new($pair[0],$pair[0])
            $t.valueEnabled = $true
            $t.valueInt = $pair[1]
            $bat.modifiedState.dict.Add($pair[0],$t)
        }
        $batBuilder = [RichTextBuilder]::new(40)
        $batteryLine.GetMethod('Write',$flags).Invoke($null,@($batBuilder,$bat,40,100,2))
        $batSnapshot = $probe::Canonical($batBuilder)
        Check ($batSnapshot.Contains('(40+2/100kJ)')) 'battery energy line folds array charge into the amount'
        Check ($probe::Runs($batBuilder).Contains('chargePerNight=2')) 'battery energy section carries chargePerNight'
        # 离线未加载本地化表时 GetLocalizedMechanic 回退键名；两种情形都算保留了自充电行
        Check ($batSnapshot.Contains('Self Recharging (3kJ)') -or $batSnapshot.Contains('mech_power_self_recharge')) 'battery self-recharge line is preserved'
        $store.isPowerOn = $true
        Check ($batteryLine.GetMethod('Prefix',$flags).Invoke($null,@([RichTextBuilder]::new(40),$bat))) 'battery without adjacent array keeps the vanilla tooltip'
        $store.isPowerOn = $false
    }
    finally { $storeField.SetValue($null,$previousStore) }

    $age = [TagState]::new('ANIMAL_AGE_TAG','ANIMAL_AGE_TAG')
    $age.valueEnabled = $true
    $age.valueInt = 1
    $animal.modifiedState.dict.Add($age.identifier,$age)
    Check ($probe::Canonical((Render-Stage $animal)).Contains('nextStage=Adolescent;remainingAgeDays=2;')) 'threshold equality advances the rat to its next stage'
    $age.valueInt = 11
    Check ($probe::Ids((Render-Stage $animal)) -eq '') 'elder rat has no countdown to the old-age mortality check'

    $custom = [AnimalSpecies]::new()
    $custom.speciesID = 'item_details_stage_probe'
    $custom.growthStages = [int[]]@(0,1,3,7,12,16)
    $species.valueString = $custom.speciesID
    $age.valueInt = 3
    Check ($probe::Ids((Render-Stage $animal)) -eq '') 'unknown species does not infer a stage from an age tag'
    [AnimalSpecies]::All.Add($custom.speciesID,$custom)
    try {
        Check ($probe::Canonical((Render-Stage $animal)).Contains('nextStage=Adult;remainingAgeDays=4;')) 'third-party animal uses the registered thresholds'
        $custom.growthStages[3] = 9
        Check ($probe::Canonical((Render-Stage $animal)).Contains('nextStage=Adult;remainingAgeDays=6;')) 'live threshold changes apply immediately'
        $custom.growthStages[4] = 9
        Check ($probe::Canonical((Render-Stage $animal)).Contains('nextStage=Elder;remainingAgeDays=6;')) 'equal thresholds skip the intermediate stage'
        $custom.growthStages[4] = 8
        Check ($probe::Ids((Render-Stage $animal)) -eq '') 'malformed thresholds suppress the countdown'
        $custom.growthStages[4] = 12
        $dead = [TagState]::new('ANIMAL_IS_DEAD_TAG','ANIMAL_IS_DEAD_TAG')
        $dead.valueEnabled = $true
        $animal.modifiedState.dict.Add($dead.identifier,$dead)
        Check ($probe::Ids((Render-Stage $animal)) -eq '') 'dead animal has no countdown'
        $dead.valueEnabled = $false
        $marker.valueEnabled = $false
        $fish = [TagState]::new('FISH_ITEM_TAG','FISH_ITEM_TAG')
        $fish.valueEnabled = $true
        $animal.modifiedState.dict.Add($fish.identifier,$fish)
        Check ($probe::Ids((Render-Stage $animal)) -eq '') 'fish do not get an additional countdown'
    }
    finally { [void][AnimalSpecies]::All.Remove($custom.speciesID) }

    # 契约样例：固定物品的快照逐字比对，双方共用同一份文件测归类。
    $fixture = Join-Path $repo 'tests/fixtures/sections/contract.txt'
    $canonical = $probe::Canonical($first) + $stageSnapshot + $genesSnapshot + $coinSnapshot
    if ($Update) {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $fixture) | Out-Null
        [IO.File]::WriteAllText($fixture, $canonical.Replace("`r`n", "`n"), [Text.UTF8Encoding]::new($false))
        Write-Output "UPDATED $fixture"
    }
    else {
        Check (Test-Path $fixture) 'section contract fixture exists (run with -Update to create it)'
        $expected = ([IO.File]::ReadAllText($fixture)).Replace("`r`n", "`n")
        Check ($canonical -eq $expected) "section snapshots match the frozen contract fixture$(if ($canonical -ne $expected) { "`n--- expected ---`n$expected--- actual ---`n$canonical" })"
    }

    # C# 5 客户端：槽位按委托的运行时类型匹配，只编译通过不够，必须真的读到同一份快照。
    $c5Path = Join-Path $repo 'tests/CSharp5Client/bin/Release/netstandard2.1/ItemDetailsClient5.dll'
    Check (Test-Path $c5Path) 'C# 5 client assembly was built before the contract tests'
    $c5 = [Reflection.Assembly]::LoadFrom($c5Path).GetType('ItemDetails.Integration.ItemDetailsClient')
    $c5Read = $c5.GetMethod('TryGetTooltipSections')
    $c5Args = [object[]]@($first, $null)
    Check ([bool]$c5Read.Invoke($null, $c5Args)) 'C# 5 client reads the live section snapshot'
    $c5Sections = @($c5Args[1])
    $c5Ids = ($c5Sections | ForEach-Object { $_.Id }) -join ','
    Check ($c5Ids -eq ($probe::Ids($first))) "C# 5 client sees the same section ids (actual: $c5Ids)"
    $c5Speed = $c5Sections | Where-Object { $_.Id -eq 'machine-speed' } | Select-Object -First 1
    Check ($c5Speed.Group -eq 'machine' -and $c5Speed.Runs.Count -gt 0 -and $c5Speed.Runs[0].Kind.Length -gt 0) 'C# 5 client exposes group and converted runs'
}
finally { $claim.Dispose(); $watch.Dispose(); $sectionApi.GetMethod('Disable',$flags).Invoke($null,@()) }
Check (!$probe::SectionAvailable()) 'section availability withdrawn on disable'
$queries = $provider.GetType('ItemDetails.LiquidQueries')
$queries.GetMethod('Enable',$flags).Invoke($null,@())
Check ($probe::LiquidAvailable()) 'liquid availability advertised independently'
$queries.GetMethod('Disable',$flags).Invoke($null,@())
Check (!$probe::LiquidAvailable()) 'liquid availability withdrawn independently'

# Exercise the same float arithmetic as RichTextBuilder.Build, including CJK rounding edges.
$barStyle = $provider.GetType('ItemDetails.ProgressBarStyle')
$lineWidth = $barStyle.GetMethod('WidthForLine', $flags, $null, [type[]]@([int], [single]), $null)
foreach ($scale in @([single]1, [single]1.5, [single]2)) {
    foreach ($length in 0..512) {
        $width = [int]$lineWidth.Invoke($null, @([int]$length, $scale))
        $budget = if ($scale -gt 1) { [int][Math]::Truncate([single]($width * [single]0.66)) } else { $width }
        if ($budget -lt $length) { throw "FAIL line width length=$length scale=$scale budget=$budget" }
        if ($scale -le 1 -and $width -ne $length) { throw 'FAIL Latin width unnecessarily expanded' }
    }
}
Check $true 'complete line width fits native Latin/CJK budgets for lengths 0..512'

# 本作的条带不折行标记；构建时把 maxCharWidth 收窄，使 0.875 预算恰好等于原来的 0.66 预算。
$narrow = $barStyle.GetMethod('NarrowForNoBreak', $flags)
foreach ($w in 1..2000) {
    $n = [int]$narrow.Invoke($null, @([int]$w))
    $want = [Math]::Max(1, [int][Math]::Truncate([single]([single]$w * [single]0.66)))
    $got = [Math]::Max(1, [int][Math]::Truncate([single]([single]$n * [single]0.875)))
    if ($got -ne $want -or $n -gt $w) { throw "FAIL narrow width=$w narrowed=$n budget=$got want=$want" }
}
Check $true 'narrowed width restores the 0.66 budget exactly for widths 1..2000'
$writerSource = Get-Content (Join-Path $repo 'src/Presentation/Tooltip/LineOutput.cs') -Raw
$marks = [regex]::Matches($writerSource, 'builder\.AddProgressBar\([^;]*\);\s*ProgressBarStyle\.MarkOwnBar\(builder\);').Count
$calls = [regex]::Matches($writerSource, 'builder\.AddProgressBar\(').Count
Check ($calls -gt 0 -and $marks -eq $calls) "every own AddProgressBar call is counted as ours ($marks/$calls)"

# Native Add depends on a live Unity renderer; pin the inline-bar newline contract without starting the game.
foreach ($file in @('MachineBatteryInfo.cs', 'MachineHydroponicLine.cs')) {
    $text = Get-Content (Join-Path $repo "src/Features/Machines/$file") -Raw
    Check ($text -notmatch 'output\.Direct\(new TooltipLine\([\s\S]*?\)\);\s*output\.DirectNextLine\(\);') "$file does not append a break after inline-bar"
    Check ($text.Contains('output.RequireWidth(ProgressBarStyle.WidthForLine(')) "$file reserves complete line width"
}
$powerSource = Get-Content (Join-Path $repo 'src/Features/Machines/MachineBatteryInfo.cs') -Raw
Check ($powerSource.Contains('WidthForLine(headLength + 1 + EnergyBarLength + 3')) 'power width includes existing head, bar brackets and tail separator'
$effectSource = Get-Content (Join-Path $repo 'src/Features/Machines/ModuleEffectAnnotation.cs') -Raw
Check ($effectSource.Contains('+ ProgressBarStyle.VisibleLength(annotation)')) 'module width includes parenthesized annotation'
# 渲染器表同时承载归属组：排版方按 group 归类，新增区块不必让对方补映射。
$renderers = $entryType.GetField('Renderers',$flags).GetValue($null)
$groupField = $renderers[0].GetType().GetField('Group',$rw)
$groups = @($renderers | ForEach-Object { [string]$groupField.GetValue($_) })
Check (($groups -notcontains '') -and ($groups -notcontains $null)) 'every renderer declares a group'
$vocabulary = @($provider.GetType('ItemDetails.Integration.TooltipGroupIds').GetFields($flags) | ForEach-Object { [string]$_.GetValue($null) })
Check (@($groups | Where-Object { $vocabulary -notcontains $_ }).Count -eq 0) "renderer groups all come from the SDK vocabulary (actual: $($groups -join ','))"
Check (($vocabulary -contains 'liquid') -and ($vocabulary -contains 'appraisal') -and ($vocabulary -contains 'contents')) 'group vocabulary covers liquid, appraisal and contents'
# 渲染层片段替换：注解按片段对象身份挂，构建前换入、构建后还原；片段被挪动或重建就不换。
$slicesType = $provider.GetType('ItemDetails.RenderSlices')
$sliceField = [RichTextBuilder].GetField('slices', [Reflection.BindingFlags]'NonPublic,Instance')
$slicesType.GetField('_slices',$flags).SetValue($null,$sliceField)
$sliceType = [RichTextBuilder].GetNestedType('TextSlice','NonPublic')
function New-Slice { [Activator]::CreateInstance($sliceType, [Reflection.BindingFlags]'Public,NonPublic,Instance', $null, @($false), $null) }
$pieces = $slicesType.GetMethod('Pieces',$flags)
Check ((($pieces.Invoke($null,@('a')),$pieces.Invoke($null,@("a`nb")),$pieces.Invoke($null,@("a`n")),$pieces.Invoke($null,@(''))) -join ',') -eq '1,3,2,0') 'piece count follows the native Add split'
$alt = New-Slice
$makeField = $slicesType.GetField('MakeSlices',$flags)
$makeField.SetValue($null, ([scriptblock]{ param($t,$s) ,[object[]]@($alt) }) -as $makeField.FieldType)
$styleType = $provider.GetType('ItemDetails.RenderSlices+Style')
$style = [Activator]::CreateInstance($styleType, $rw, $null, @([RenderHandler+ColorPalette]::None,$false,$false,$false,$false,[RenderHandler+ColorPalette]::None,[RenderHandler+ColorPalette]::None,[RenderHandler+ColorPalette]::None), $null)
$annotate = $slicesType.GetMethod('Annotate',$flags)
$before = $slicesType.GetMethod('BeforeBuild',$flags)
$after = $slicesType.GetMethod('AfterBuild',$flags)
$sb = [RichTextBuilder]::new(40)
$list = $sliceField.GetValue($sb)
$s0 = New-Slice; $s1 = New-Slice; $s2 = New-Slice
$list.Add($s0); $list.Add($s1)
$annotate.Invoke($null,@($sb, 1, "水`u{3000}1 mL`u{3000}50%", $style, 'pos-row'))
$list.Add($s2)
$state = [object[]]@($sb, $null)
$before.Invoke($null,$state)
Check ($state[1] -ne $null -and [object]::ReferenceEquals($list[1],$alt) -and $list.Count -eq 3) 'annotated slice is swapped in before Build'
[void]$after.Invoke($null,@($sb, $state[1], $null))
Check ([object]::ReferenceEquals($list[1],$s1) -and [object]::ReferenceEquals($list[2],$s2)) 'builder is restored to canonical slices after Build'
# 第三方重排：Clear 后写入新片段，注解不再命中。
$sb.Clear(); $list.Add((New-Slice))
$state = [object[]]@($sb, $null); $before.Invoke($null,$state)
Check ($state[1] -eq $null) 'relayout with fresh slices leaves the text alone'
# 描述：开启「提示框文字格式化」时一律按行宽预折行并缩小字号（缩小标签会被原版折行算进下标，
# 所以不能交给原版折）；这是渲染写法，正文仍是原文，Build 后必须还原成原片段。
$sb2 = [RichTextBuilder]::new(40); $l2 = $sliceField.GetValue($sb2); $d = New-Slice; $l2.Add($d)
$annotate.Invoke($null,@($sb2, 0, ('长' * 60), $style, $null))
$state = [object[]]@($sb2, $null); $before.Invoke($null,$state)
Check ($state[1] -ne $null -and $l2.Count -eq 1 -and [object]::ReferenceEquals($l2[0],$alt)) 'description is swapped to its pre-wrapped, shrunk slices'
[void]$after.Invoke($null,@($sb2, $state[1], $null))
Check ($l2.Count -eq 1 -and [object]::ReferenceEquals($l2[0],$d)) 'pre-wrapped description is restored to the canonical slice after Build'

# 只换写法的行：正文留原版，原版窗口构建时换成显示写法，Build 后还原。
$sb3 = [RichTextBuilder]::new(40); $l3 = $sliceField.GetValue($sb3)
$v0 = New-Slice; $v1 = New-Slice; $l3.Add($v0); $l3.Add($v1)
$annotate.Invoke($null, @($sb3, 1, '预估价值: 1, 基础价值: 2', $style, '售价: 1'))
$state = [object[]]@($sb3, $null); $before.Invoke($null,$state)
Check ($state[1] -ne $null -and $l3.Count -eq 2 -and [object]::ReferenceEquals($l3[0],$v0) -and [object]::ReferenceEquals($l3[1],$alt)) 'native line is swapped for its display text'
[void]$after.Invoke($null,@($sb3, $state[1], $null))
Check ([object]::ReferenceEquals($l3[1],$v1)) 'native line slice comes back after Build'
# 带信息的行必须写进正文并回放：区块 runs 与 builder 文本是同一份，重排方不会丢数据。
$tpSource = Get-Content (Join-Path $repo 'src/Presentation/Tooltip/TooltipPipeline.cs') -Raw
foreach ($id in @('price', 'calories')) {
    $m = [regex]::Match($tpSource, "new TooltipSections\.Writer\([^)]*""$id""[^)]*\)")
    Check ($m.Success) "section $id is produced by the tooltip pipeline"
    $tail = $tpSource.Substring($m.Index, [Math]::Min(1600, $tpSource.Length - $m.Index))
    Check ($tail.Contains('.Emit()')) "section $id is replayed into the builder, not only annotated"
}
Check ((Get-Content (Join-Path $repo 'src/Features/Machines/ModuleEffectAnnotation.cs') -Raw).Contains('output.Emit();')) 'machine-effect is replayed into the builder'
$slicesType.GetField('_slices',$flags).SetValue($null,$null)
