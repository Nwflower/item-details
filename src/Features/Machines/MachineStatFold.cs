using System;
using System.Globalization;
using System.Runtime.CompilerServices;

namespace ItemDetails;

/// <summary>
/// 把原版机器在 <c>MachineryHelper.CreateMachineryTooltip</c> 之前写出的产能/产率行
/// 折进对应 <c>[性能]</c> / <c>[质量]</c> 色块的第三列（与自学习强化机同款做法，但原版行先于色块出现，无需占位回填）。
///
/// 适用范围：1.0.1 新增的拆解机（<c>deconstructor</c>）与回收机（<c>recycler</c>）。
/// - 不引用、不反射 1.0.1 专属类型，单 DLL 兼容 0.46 / 1.0.0 / 1.0.1.x，v3/v4/v5 扫描器均零权限；
/// - 回收机的产率加成由原版动态封顶（<c>GetHighestUsefulYieldPercent</c>），直接复用原版文字不写死公式；
/// - 仅在对应色块行实际会画出时（已受模组加成且对应加成非 0）才捕获折叠；否则保留原版行，不丢信息；
/// - 有第三方区块读取方（<c>TooltipSections.HasListeners</c>）时由调用方保留原版行，保证对方能读到原文。
/// </summary>
internal static class MachineStatFold
{
    private const string Slot = "\u0003";
    private const string ModuleActiveTag = "IS_RECEIVING_BONUS_FROM_MODULE_BOOL";
    private const string PerfBonusTag = "TOTAL_PERCENTAGE_PERFORMANCE_BONUS_INT";
    private const string QualBonusTag = "TOTAL_PERCENTAGE_QUALITY_BONUS_INT";

    private readonly struct Rule
    {
        internal readonly string MachineId;
        internal readonly char Kind;
        internal readonly string LocKey;
        internal readonly string Fallback;
        internal readonly string BonusTag;

        internal Rule(string machineId, char kind, string locKey, string fallback, string bonusTag)
        {
            MachineId = machineId;
            Kind = kind;
            LocKey = locKey;
            Fallback = fallback;
            BonusTag = bonusTag;
        }
    }

    private static readonly Rule[] Rules =
    {
        new("deconstructor", ModuleStatEffects.Performance,
            "mech_deconstructor_tooltip_capacity", "Deconstruction Capacity: {0} Parts per night", PerfBonusTag),
        new("deconstructor", ModuleStatEffects.Quality,
            "mech_deconstructor_tooltip_yield", "Material Yield: {0}%", QualBonusTag),
        new("recycler", ModuleStatEffects.Performance,
            "mech_recycler_tooltip_capacity", "Recycling Capacity: {0} Items per night", PerfBonusTag),
        new("recycler", ModuleStatEffects.Quality,
            "mech_recycler_tooltip_yield_bonus", "Yield Bonus: {0}%", QualBonusTag),
    };

    private sealed class Box
    {
        internal GameItem? Item;
        internal int BuildId;
        internal string? Perf;
        internal string? Qual;
    }

    private static readonly ConditionalWeakTable<RichTextBuilder, Box> Captured = new();
    private static string _locale = "";
    private static (string Head, string Tail)?[]? _templates;

    /// <summary>该行是拆解机或回收机的产能/产率行、且对应色块行会画出时记录文本并返回 true（调用方丢弃原行）。</summary>
    internal static bool Capture(RichTextBuilder builder, string text, GameItem? item)
    {
        try
        {
            if (builder == null || item == null || string.IsNullOrEmpty(text)) return false;
            string? id = item.identifier;
            bool isDeconstructor = string.Equals(id, "deconstructor", StringComparison.Ordinal)
                || GameRead.IsTag(item, "DECONSTRUCTOR_TAG");
            bool isRecycler = !isDeconstructor && (string.Equals(id, "recycler", StringComparison.Ordinal)
                || GameRead.IsTag(item, "RECYCLER_TAG"));
            if (!isDeconstructor && !isRecycler)
                return false;

            if (!GameRead.IsTag(item, "machinery") || !GameRead.TagBool(item, ModuleActiveTag))
                return false;
            // 有第三方显式接管该机器的模组注释时，保留原版行不折叠，避免与第三方批注冲突或丢失原文。
            if (ThirdPartyProviders.HasMachineProvider(item))
                return false;

            string machineKey = isDeconstructor ? "deconstructor" : "recycler";
            EnsureTemplates();
            string trimmed = text.Trim();
            for (int i = 0; i < Rules.Length; i++)
            {
                ref readonly var rule = ref Rules[i];
                if (!string.Equals(machineKey, rule.MachineId, StringComparison.Ordinal)) continue;
                if ((GameRead.TagInt(item, rule.BonusTag) ?? 0) == 0) continue;
                if (_templates![i] is not var (head, tail)) continue;
                if (!Matches(trimmed, head, tail)) continue;

                int buildId = TooltipPipeline.BuildId;
                var box = Captured.GetOrCreateValue(builder);
                if (!ReferenceEquals(box.Item, item) || box.BuildId != buildId)
                {
                    box.Item = item;
                    box.BuildId = buildId;
                    box.Perf = null;
                    box.Qual = null;
                }
                if (rule.Kind == ModuleStatEffects.Performance) box.Perf = trimmed;
                else box.Qual = trimmed;
                return true;
            }
            return false;
        }
        catch { return false; }
    }

    /// <summary>取出当前物品与当前构建轮次捕获的同行说明，供 <see cref="ModuleEffectAnnotation"/> 写进色块第三列。</summary>
    internal static string? Take(RichTextBuilder builder, GameItem? item, char kind)
    {
        if (builder == null || item == null || !Captured.TryGetValue(builder, out var box)) return null;
        if (!ReferenceEquals(box.Item, item) || box.BuildId != TooltipPipeline.BuildId)
        {
            box.Item = null;
            box.Perf = null;
            box.Qual = null;
            return null;
        }
        if (kind == ModuleStatEffects.Performance)
        {
            string? value = box.Perf;
            box.Perf = null;
            return value;
        }
        if (kind == ModuleStatEffects.Quality)
        {
            string? value = box.Qual;
            box.Qual = null;
            return value;
        }
        return null;
    }

    private static bool Matches(string text, string head, string tail)
    {
        if (text.Length <= head.Length + tail.Length) return false;
        if (!text.StartsWith(head, StringComparison.Ordinal) || !text.EndsWith(tail, StringComparison.Ordinal))
            return false;
        string middle = text.Substring(head.Length, text.Length - head.Length - tail.Length).Trim();
        return int.TryParse(middle, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out _);
    }

    private static void EnsureTemplates()
    {
        string locale = Loc.Code;
        if (_templates != null && _locale == locale) return;

        var parsed = new (string Head, string Tail)?[Rules.Length];
        for (int i = 0; i < Rules.Length; i++)
        {
            string sample;
            try { sample = LocHelper.GetLocalizedMechanicOrDefault(Rules[i].LocKey, Rules[i].Fallback, Slot); }
            catch { sample = string.Format(Rules[i].Fallback, Slot); }
            int at = sample.IndexOf(Slot, StringComparison.Ordinal);
            if (at >= 0)
                parsed[i] = (sample.Substring(0, at).Trim(), sample.Substring(at + Slot.Length).Trim());
        }
        _templates = parsed;
        _locale = locale;
    }
}
