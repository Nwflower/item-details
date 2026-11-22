using System;
using System.Collections.Generic;
using UnityEngine;

namespace ItemDetails;

/// <summary>
/// 玩家拥有的活体动物快照，按物种分组。
///
/// 为什么需要：基因表要判断「这条等位基因是不是已拥有同种个体里的最大值」，
/// 而 <c>EmporiumEntry.GetAllOwnedItems()</c> 会递归遍历十几棵容器树（见 <see cref="ScannerInventory"/>）。
/// 这里按 TTL 缓存一份只含活体动物的分组列表：买、卖、死亡最多滞后 <see cref="CacheSeconds"/> 秒，
/// 换来悬停路径上的一次字典级查询。物种实例与原版 <c>HusbandryHelper.GetSpecies</c> 同源
/// （都取自 <c>AnimalSpecies.All</c>），可以直接按引用归组。
///
/// 只读；主菜单或读档前 <see cref="EmporiumEntry"/> 为空时返回空列表，不抛。
/// 离线契约测试没有原生时钟，与 ScannerInventory 同一口径降级为空。
/// </summary>
internal static class AnimalGeneRecords
{
    /// <summary>与 ScannerInventory 同一缓存时长：够短，刚买/刚生就能计入；够长，悬停不反复全库遍历。</summary>
    private const float CacheSeconds = 2f;

    private static readonly Dictionary<AnimalSpecies, List<GameItem>> BySpecies = new();
    private static readonly List<GameItem> Empty = new();
    private static float _at = -999f;
    private static int _snapshotVersion = -1;
    private static bool _warned;

    /// <summary>该物种已拥有的活体动物；没有时返回空列表（不分配）。</summary>
    internal static List<GameItem> Owned(AnimalSpecies species)
    {
        Refresh();
        return BySpecies.TryGetValue(species, out var list) ? list : Empty;
    }

    internal static void Stop()
    {
        BySpecies.Clear();
        _at = -999f;
        _snapshotVersion = -1;
    }

    private static void Refresh()
    {
        // 非 Unity 宿主（离线契约测试）没有原生时钟：按「没有动物」降级，不把 ECall 抛进悬停路径。
        float now;
        try { now = Time.unscaledTime; } catch { return; }
        // 时钟回退（now < _at）按过期处理，与 ScannerInventory 同一口径。
        if (now >= _at && now - _at < CacheSeconds && _snapshotVersion == OwnedInventorySnapshot.Version) return;
        _at = now;
        BySpecies.Clear();
        try
        {
            var owned = OwnedInventorySnapshot.Get();
            _snapshotVersion = OwnedInventorySnapshot.Version;
            if (owned == null) return;   // 主菜单 / 读档前

            for (int i = 0; i < owned.Count; i++)
            {
                var item = owned[i];
                if (item == null) continue;
                if (!GameRead.TagEnabled(item, HusbandryHelper.ANIMAL_ITEM_TAG)) continue;
                if (GameRead.TagEnabled(item, HusbandryHelper.ANIMAL_IS_DEAD_TAG)) continue;
                string? speciesId = GameRead.TagString(item, HusbandryHelper.ANIMAL_SPECIES_TAG);
                if (speciesId == null || !AnimalSpecies.All.TryGetValue(speciesId, out var species)) continue;
                if (!BySpecies.TryGetValue(species, out var list))
                    BySpecies[species] = list = new List<GameItem>();
                list.Add(item);
            }
        }
        catch (Exception ex)
        {
            // 读失败不应该每次悬停都刷日志：缓存已置空，按「没有动物」处理。
            if (!_warned)
            {
                _warned = true;
                Log.Warn("AnimalGeneRecords", ex);
            }
            BySpecies.Clear();
        }
    }
}
