using System;
using System.Collections.Generic;
using HarmonyLib;
using UnityEngine;

namespace ItemDetails;

/// <summary>按当前垃圾桶内容预览地下交易所的夜间兑换，不执行成交回调。</summary>
internal static class TrashExchangePreview
{
    private static GameItem? _trashcan;
    private static ExchangeManager? _exchange;
    private static string _locale = "";
    private static float _scannedAt = -1f;
    private static List<string> _rewards = new();

    internal static bool Append(TooltipSections.Writer output, GameItem item)
    {
        if (!ModSettings.InfoEnhance || !ReferenceEquals(item, EmporiumEntry.Instance?.trashcan)
            || !PlayerStore.HasInstance)
            return false;

        var exchange = PlayerStore.Instance.exchangeManager;
        if (exchange?.isExchangeUnlocked != true) return false;

        var janitorial = StoreService.GetJanitorialService();
        if (janitorial?.IsActive() != true || StoreReputation.IsPerkUnlocked("BM_DISTRUSTED"))
            return false;

        float now = Time.unscaledTime;
        string locale = Loc.Code;
        if (!ReferenceEquals(item, _trashcan) || !ReferenceEquals(exchange, _exchange)
            || locale != _locale || now < _scannedAt || ContentsRefresh.Due(now, _scannedAt))
        {
            _rewards = Preview(exchange, GraphUtils.FindAllChildrenType<GameItem>(item));
            _trashcan = item;
            _exchange = exchange;
            _locale = locale;
            _scannedAt = now;
        }

        if (_rewards.Count == 0) return false;
        foreach (string reward in _rewards)
            output.AddLine(Loc.T("exchange.tonight", "Expected tonight: {0}", reward),
                RenderHandler.ColorPalette.LightCyan);
        return true;
    }

    private static readonly System.Reflection.MethodInfo? HandleExchangeMethod =
        AccessTools.Method(typeof(ExchangeManager), nameof(ExchangeManager.HandleExchange));
    private static readonly System.Reflection.MethodInfo? GetRequiredItemsMethod =
        AccessTools.Method(typeof(ExchangeBarter), nameof(ExchangeBarter.GetRequiredItems));
    private static readonly System.Reflection.MethodInfo? CanAcceptMethod =
        AccessTools.Method(typeof(ExchangeBarter), nameof(ExchangeBarter.CanAccept));
    private static readonly System.Reflection.MethodInfo? AcceptMethod =
        AccessTools.Method(typeof(ExchangeBarter), nameof(ExchangeBarter.Accept));
    // 1.0.1+ 改由两轮 TryAccept(bool) / FindPayment(bool) 结算并支持黑客钥匙卡次数；
    // 仅反射旧版已存在的 ExchangeBarter 上的方法，绝不按名字查找 1.0.1 新增类型，保持 1.0.0 扫描器零权限。
    private static readonly System.Reflection.MethodInfo? TryAcceptMethod =
        AccessTools.Method(typeof(ExchangeBarter), "TryAccept", new[] { typeof(bool) });
    private static readonly System.Reflection.MethodInfo? FindPaymentMethod =
        AccessTools.Method(typeof(ExchangeBarter), "FindPayment", new[] { typeof(bool) });
    private static readonly bool SupportsStoredAccess = TryAcceptMethod != null;

    private const string HackedKeycardTag = "HACKED_KEYCARD_TAG";
    private const string HackedKeycardChargesTag = "HACKED_KEYCARD_CHARGES_STRING";
    private const string CommandLockId = "LOCK_ID_COMMAND";

    private static readonly Dictionary<string, string> KeycardLockIds = new(StringComparer.Ordinal)
    {
        ["ser_keycard"] = "LOCK_ID_SER",
        ["sup_keycard"] = "LOCK_ID_SUP",
        ["med_keycard"] = "LOCK_ID_MED",
        ["eng_keycard"] = "LOCK_ID_ENG",
        ["sci_keycard"] = "LOCK_ID_SCI",
        ["sec_keycard"] = "LOCK_ID_SEC",
        ["cmd_keycard"] = CommandLockId,
    };

    private const float PatchCheckSeconds = 5f;
    private static float _patchCheckedAt = float.MinValue;
    private static bool _corePatched;
    private static bool _nativeAccept = true;

    internal static void Reset()
    {
        _trashcan = null;
        _exchange = null;
        _scannedAt = -1f;
        _patchCheckedAt = float.MinValue;
        _rewards.Clear();
    }

    private static bool IsPatched(System.Reflection.MethodInfo? method)
        => method != null && Harmony.GetPatchInfo(method) != null;

    private static bool CheckExchangePatches(out bool nativeAccept)
    {
        float now = 0f;
        bool hasClock = false;
        try { now = Time.unscaledTime; hasClock = true; } catch { }
        if (hasClock && now >= _patchCheckedAt && now - _patchCheckedAt < PatchCheckSeconds)
        {
            nativeAccept = _nativeAccept;
            return _corePatched;
        }

        bool core;
        if (SupportsStoredAccess)
        {
            // 1.0.1+ HandleExchange 不再调用 CanAccept/GetRequiredItems/Accept，改查新版入口。
            core = IsPatched(HandleExchangeMethod) || IsPatched(FindPaymentMethod) || IsPatched(TryAcceptMethod);
            nativeAccept = !IsPatched(TryAcceptMethod);
        }
        else
        {
            core = IsPatched(HandleExchangeMethod) || IsPatched(GetRequiredItemsMethod) || IsPatched(CanAcceptMethod);
            nativeAccept = !IsPatched(AcceptMethod);
        }
        if (hasClock)
        {
            _corePatched = core;
            _nativeAccept = nativeAccept;
            _patchCheckedAt = now;
        }
        return core;
    }

    // PlayerStore resets the nightly counters, then ExchangeManager visits each eligible offer
    // in descending priority (1.0.1+: two passes {false, true} for command-keycard wildcard).
    // Reserve matched objects and hacked-keycard charges on local copies without mutating real items.
    internal static List<string> Preview(ExchangeManager exchange, List<GameItem> items)
    {
        var rewards = new List<string>();
        if (items.Count == 0) return rewards;

        // 有补丁重写配方匹配或结算顺序时，按原版模拟可能连成交与否都不准。
        if (CheckExchangePatches(out bool nativeAccept))
            return rewards;
        var stock = new List<GameItem>(items);
        var offers = new List<ExchangeBarter>(exchange.activeBarter);
        foreach (var offer in exchange.promotionalBarter)
            if (exchange.activePromotionalBarterIds.Contains(offer.identifier))
                offers.Add(offer);
        offers.Sort((left, right) => right.priority.CompareTo(left.priority));

        var remainingQuota = new int[offers.Count];
        for (int i = 0; i < offers.Count; i++)
            remainingQuota[i] = offers[i].barterCounterPerNight;

        Dictionary<GameItem, Dictionary<string, int>>? cardCharges = SupportsStoredAccess ? ReadCardCharges(stock) : null;
        bool[] passes = SupportsStoredAccess ? new[] { false, true } : new[] { false };

        var selected = new List<GameItem>();
        var spentCharges = new List<(GameItem Card, string LockId)>();
        foreach (bool allowCommandWildcard in passes)
        {
            for (int offerIndex = 0; offerIndex < offers.Count; offerIndex++)
            {
                var offer = offers[offerIndex];
                if (remainingQuota[offerIndex] <= 0 || offer.conditions.Count == 0) continue;
                selected.Clear();
                spentCharges.Clear();
                bool matchedAll = true;
                foreach (var condition in offer.conditions)
                {
                    GameItem? match = null;
                    for (int i = 0; i < stock.Count; i++)
                    {
                        var candidate = stock[i];
                        if (!selected.Contains(candidate) && condition.IsItemValid(candidate))
                        {
                            match = candidate;
                            break;
                        }
                    }
                    if (match != null)
                    {
                        selected.Add(match);
                        continue;
                    }

                    if (cardCharges != null && TryFindStoredAccess(stock, cardCharges, spentCharges, condition,
                            allowCommandWildcard, out var card, out string usedLock))
                    {
                        spentCharges.Add((card, usedLock));
                        continue;
                    }

                    matchedAll = false;
                    break;
                }
                if (!matchedAll) continue;

                remainingQuota[offerIndex]--;
                string? reward = TrashExchangeRewards.Describe(offer, selected, nativeAccept);
                if (reward != null) rewards.Add(reward);
                foreach (var consumed in selected)
                {
                    stock.Remove(consumed);
                    cardCharges?.Remove(consumed);
                    // 成交会连同容器内容一起销毁，后续配方不能再拿这些内容物或其钥匙卡次数。
                    if (consumed.contentWindow == null) continue;
                    foreach (var child in GraphUtils.FindAllChildrenType<GameItem>(consumed))
                    {
                        stock.Remove(child);
                        cardCharges?.Remove(child);
                    }
                }
                if (cardCharges != null)
                {
                    foreach (var (card, usedLock) in spentCharges)
                    {
                        if (cardCharges.TryGetValue(card, out var map) && map.TryGetValue(usedLock, out int left))
                            map[usedLock] = left - 1;
                    }
                }
                if (stock.Count == 0) return rewards;
            }
        }
        return rewards;
    }

    /// <summary>只读解析垃圾桶内黑客空白钥匙卡的剩余权限次数，绝不调用会写入标签的 GetTagReadonly。</summary>
    private static Dictionary<GameItem, Dictionary<string, int>> ReadCardCharges(List<GameItem> stock)
    {
        var result = new Dictionary<GameItem, Dictionary<string, int>>(ReferenceIdentityComparer<GameItem>.Instance);
        foreach (var item in stock)
        {
            if (item == null || !GameRead.IsTag(item, HackedKeycardTag)) continue;
            string? raw = GameRead.TagString(item, HackedKeycardChargesTag);
            if (string.IsNullOrEmpty(raw)) continue;
            var map = ParseCharges(raw!);
            if (map.Count > 0) result[item] = map;
        }
        return result;
    }

    /// <summary>解析 `LOCK_ID_X=n;...` 格式（与 HackedKeycardHelper.GetAllCharges 同口径）。</summary>
    internal static Dictionary<string, int> ParseCharges(string raw)
    {
        var map = new Dictionary<string, int>(StringComparer.Ordinal);
        if (string.IsNullOrEmpty(raw)) return map;
        foreach (string entry in raw.Split(';'))
        {
            int eq = entry.LastIndexOf('=');
            if (eq <= 0) continue;
            if (!int.TryParse(entry.Substring(eq + 1), out int count) || count <= 0) continue;
            string lockId = entry.Substring(0, eq);
            map.TryGetValue(lockId, out int existing);
            map[lockId] = existing + count;
        }
        return map;
    }

    private static bool TryFindStoredAccess(List<GameItem> stock,
        Dictionary<GameItem, Dictionary<string, int>> cardCharges, List<(GameItem Card, string LockId)> spentCharges,
        BarterCondition condition, bool allowCommandWildcard, out GameItem card, out string usedLock)
    {
        card = null!;
        usedLock = "";
        if (string.IsNullOrEmpty(condition.requiredItemId) || !string.IsNullOrEmpty(condition.requiredItemTag))
            return false;
        if (!KeycardLockIds.TryGetValue(condition.requiredItemId, out string lockId))
            return false;

        if (FindCardWithCharge(stock, cardCharges, spentCharges, lockId, out card))
        {
            usedLock = lockId;
            return true;
        }
        if (allowCommandWildcard && lockId != CommandLockId
            && FindCardWithCharge(stock, cardCharges, spentCharges, CommandLockId, out card))
        {
            usedLock = CommandLockId;
            return true;
        }
        return false;
    }

    private static bool FindCardWithCharge(List<GameItem> stock,
        Dictionary<GameItem, Dictionary<string, int>> cardCharges, List<(GameItem Card, string LockId)> spentCharges,
        string lockId, out GameItem card)
    {
        // 原版 ExchangeBarter.FindStoredAccess 不排除本笔已被选作实物的卡（usedItems 仅用于实物匹配闭包），
        // 因此同一张被骇卡在本笔交易中既可作为实物又可扣权限，成交后随 selected 移除并清掉剩余次数。
        for (int i = 0; i < stock.Count; i++)
        {
            var candidate = stock[i];
            if (!cardCharges.TryGetValue(candidate, out var map)) continue;
            if (!map.TryGetValue(lockId, out int available) || available <= 0) continue;
            int reserved = 0;
            for (int j = 0; j < spentCharges.Count; j++)
                if (ReferenceEquals(spentCharges[j].Card, candidate) && spentCharges[j].LockId == lockId)
                    reserved++;
            if (reserved < available)
            {
                card = candidate;
                return true;
            }
        }
        card = null!;
        return false;
    }
}
