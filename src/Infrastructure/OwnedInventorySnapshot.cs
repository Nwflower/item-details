using System;
using System.Collections.Generic;
using UnityEngine;

namespace ItemDetails;

/// <summary>
/// 共享的玩家拥有物品快照：合并扫描器、净化手段、活体动物与彩票四处的
/// <c>EmporiumEntry.GetAllOwnedItems()</c> 全库递归遍历，避免大存档下每 2 秒各自重复扫树。
///
/// 只读；停用或场景重置时由 <see cref="Reset"/> 释放列表引用，不跨会话持有物品。
/// </summary>
internal static class OwnedInventorySnapshot
{
    private const float CacheSeconds = 2f;

    private static List<GameItem>? _items;
    private static float _at = -999f;
    private static int _version;

    /// <summary>快照版本号：每次成功刷新自增，供下游判断是否需要重建自己的过滤视图。</summary>
    internal static int Version => _version;

    /// <summary>
    /// 取当前 2 秒 TTL 内的全库快照；<see cref="EmporiumEntry.Instance"/> 为空或非 Unity 宿主时返回 null。
    /// 异常由调用方按各自日志策略处理（快照层不吞异常也不刷日志）。
    /// </summary>
    internal static List<GameItem>? Get()
    {
        float now;
        try { now = Time.unscaledTime; } catch { return null; }

        if (_items != null && now >= _at && now - _at < CacheSeconds)
            return _items;

        var emporium = EmporiumEntry.Instance;
        if (emporium == null)
        {
            _items = null;
            _at = now;
            return null;
        }

        _items = emporium.GetAllOwnedItems();
        _at = now;
        _version++;
        return _items;
    }

    /// <summary>主动失效（例如刚净化完消耗了药片/滤芯），下次 <see cref="Get"/> 立即重扫。</summary>
    internal static void Invalidate()
    {
        _items = null;
        _at = -999f;
    }

    internal static void Reset()
    {
        Invalidate();
        _version = 0;
    }
}
