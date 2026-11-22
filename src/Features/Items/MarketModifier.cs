using System;
using System.Collections.Generic;
using System.Text;

namespace ItemDetails;

/// <summary>
/// 市场修正：把「当前生效的店铺事件」对这件物品的价格影响显示出来。
///
/// 依据（0.46D）：
///   StoreStation.Instance.storeEventManager.GetActiveEvents()  → 当前生效事件
///   StoreEvent.negociationDatas                                → 逐条价格修正
///   NegociationData.itemType / value（百分比）/ publicDisplay（短文案）
///   NegociationData.IsNegociationDataAffectItem(item)          → 是否作用于该物品
///
/// 游戏结算里这些 value 就是 `marketMult`（`GetCurrentValue` 中累加），
/// 所以显示的百分比与真实价格修正同源。
/// 用事件的日历标题（GetDisplayName）而不是报纸标题或长描述，避免撑长 tooltip。
/// </summary>
internal static class MarketModifier
{
    private const int MaxLines = 3;

    internal static List<string> Collect(GameItem? item, TooltipSections.Writer output = default)
    {
        var lines = new List<string>();
        try
        {
            if (item == null) return lines;

            var station = StoreStation.Instance;
            if (station == null) return lines;
            var mgr = station.storeEventManager;
            if (mgr == null) return lines;

            List<StoreEvent>? events = null;
            try { events = mgr.GetActiveEvents(); } catch { }
            if (events == null || events.Count == 0) return lines;

            var modifiers = output.Capturing ? new List<(string Id, string Label, int Percent)>() : null;
            var sb = new StringBuilder();
            int shown = 0;

            foreach (var ev in events)
            {
                if (ev?.negociationDatas == null) continue;
                foreach (var nd in ev.negociationDatas)
                {
                    if (nd == null) continue;
                    bool affects;
                    try { affects = nd.IsNegociationDataAffectItem(item); }
                    catch { continue; }
                    if (!affects) continue;

                    // 同一条修正若已作为可见标签特性挂在物品上（原版会写成「[标签] 受…影响」），
                    // 就不再重复显示「市场：…」；特性缺失时这里仍兜底。
                    if (AlreadyLabeled(item, nd.identifier)) continue;

                    if (shown >= MaxLines) break;
                    if (shown > 0) sb.Append(Loc.T("list.sep", ", "));

                    // 日历上的事件标题（StoreEvent.GetDisplayName：displayName，缺省回退报纸标题）。
                    // publicDisplay 是报纸上的短标题，和玩家在日历里看到的名字对不上。
                    string label = Safe(() => ev.GetDisplayName());
                    if (string.IsNullOrEmpty(label)) label = Safe(() => nd.publicDisplay);
                    if (string.IsNullOrEmpty(label)) label = nd.identifier ?? "?";

                    modifiers?.Add((nd.identifier ?? "", label, nd.value));
                    string pct = nd.value > 0 ? $"+{nd.value}%" : $"{nd.value}%";
                    sb.Append(label).Append(' ').Append(pct);
                    shown++;
                }
                if (shown >= MaxLines) break;
            }

            if (modifiers?.Count > 0) output.Field("modifiers", modifiers.AsReadOnly());
            if (shown > 0)
                lines.Add(Loc.T("market.line", "Market: {0}", sb.ToString()));
        }
        catch (Exception ex)
        {
            Log.Warn("MarketModifier", ex);
        }
        return lines;
    }

    private static string Safe(Func<string?> f)
    {
        try { return f() ?? ""; } catch { return ""; }
    }

    /// <summary>
    /// 这条市场修正是否已作为可见标签特性挂在物品上。游戏按同一个 <c>NegociationData.identifier</c>
    /// 给物品挂特性（<c>ItemFeature.CreateAndAddFeatureFromEvent</c>，并用该 identifier 去重），
    /// 原版 <c>LabelerHelper.CreateLabeledItemTooltip</c> 再把它写成「[标签]」行。据此按 identifier 去重，
    /// 避免「[标签] 受…影响 (+35%)」与「市场：… +35%」重复显示同一条修正。
    /// 可见判定与原版一致：已揭露（IsExposed）或非公开隐藏（!GetPublicHidden）；读取失败按未挂标签处理，保留兜底。
    /// </summary>
    private static bool AlreadyLabeled(GameItem item, string? identifier)
    {
        if (string.IsNullOrEmpty(identifier)) return false;
        try
        {
            var features = item.itemFeatures;
            if (features == null) return false;
            foreach (var f in features)
            {
                if (f == null || !string.Equals(f.identifier, identifier, StringComparison.Ordinal)) continue;
                if (f.IsExposed() || !f.GetPublicHidden()) return true;
            }
        }
        catch { }
        return false;
    }
}
