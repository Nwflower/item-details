using System;
using System.Collections.Generic;
using HarmonyLib;
using UnityEngine;

namespace ItemDetails;

/// <summary>
/// 遍历玩家拥有物品的 tooltip：点一下按钮，从第一件开始逐件构建完整 tooltip（原版 + 所有模组补丁），
/// 居中显示在屏幕上；一件渲染完成稍作停留即自动换下一件，Esc 或再点按钮停止。
///
/// 可行性依据（反编译正式版）：
///   - 运行时每件具体物品都是 <see cref="GameItemElement"/>（继承链 GameItemElement : GameItem），
///     自带公开 <c>GetTooltip()</c>，对任意拥有物品直接调用即可拿到完整富文本，无需悬停或另建 UI 元素；
///   - <c>OverlayHandler.ShowTooltip(屏幕坐标, RichText, 宽度)</c> 把原生提示框摆到指定位置并夹取边界；
///   - <c>ItemTooltipHandler.OnEventUpdate</c> 每帧没悬停就 HideTooltip，所以用 LateUpdate 在它之后
///     重新 Show 到屏幕中心，就能稳定停住。
///
/// 只在「调试日志」开关打开时往 F9 面板注册按钮（<see cref="ModHelper.AddDebugFunction"/>）；
/// 关闭即撤销。纯只读：不写标签、不改存档、不执行成交回调。个别物品构建失败就跳过并计数。
/// </summary>
internal static class TooltipTour
{
    private const string ModId = "item_details";
    private const string ButtonName = "Tour Item Tooltips (Item Details)";

    /// <summary>一件渲染完成后至少停留这么久再换，避免一闪而过看不清；不是固定长 dwell。</summary>
    private const float MinShowSeconds = 0.1f;

    private static bool _registered;
    private static GameObject? _tickerGo;
    private static Ticker? _ticker;

    internal static void Install(PatchScope scope)
    {
        // 配置每次写盘（开关一点就 Set→Save）都同步一次按钮注册，开关变化即时生效。
        var save = AccessTools.Method(typeof(ModConfig), "Save", Type.EmptyTypes);
        if (save != null)
            scope.Patch(save, postfix: new HarmonyMethod(typeof(TooltipTour), nameof(AfterSave)));
        scope.OnDispose(Remove);
        SyncRegistration();   // 启动时按已保存的开关状态决定要不要注册
    }

    private static void AfterSave() => SyncRegistration();

    /// <summary>按当前调试开关增删 F9 按钮；幂等。</summary>
    internal static void SyncRegistration()
    {
        try
        {
            bool want = ModSettings.Debug;
            if (want && !_registered)
            {
                ModHelper.AddDebugFunction(ModId, ModHelper.DEBUG_CATEGORY_SPECIAL, ButtonName, Toggle);
                _registered = true;
            }
            else if (!want && _registered)
            {
                ModHelper.RemoveDebugFunctions(ModId);
                _registered = false;
            }
        }
        catch (Exception ex) { Log.Warn("TooltipTour.Register", ex); }
    }

    internal static void Remove()
    {
        Stop();
        if (_registered)
        {
            try { ModHelper.RemoveDebugFunctions(ModId); } catch { }
            _registered = false;
        }
    }

    /// <summary>F9 按钮回调：正在遍历就停止，否则开始。</summary>
    internal static void Toggle()
    {
        if (_ticker != null) Stop();
        else Start();
    }

    private static void Start()
    {
        List<GameItem>? owned = null;
        try { owned = EmporiumEntry.Instance?.GetAllOwnedItems(); }
        catch (Exception ex) { Log.Warn("TooltipTour.Owned", ex); }
        if (owned == null || owned.Count == 0)
        {
            Log.Msg("[tour] 没有可遍历的拥有物品（需要在店内）。");
            return;
        }

        var items = new List<GameItemElement>(owned.Count);
        foreach (var it in owned)
            if (it is GameItemElement el) items.Add(el);
        if (items.Count == 0)
        {
            Log.Msg("[tour] 拥有物品都不是可构建 tooltip 的元素。");
            return;
        }

        Stop();   // 防御：清掉可能残留的上一轮
        _tickerGo = new GameObject("ItemDetails_TourTicker");
        UnityEngine.Object.DontDestroyOnLoad(_tickerGo);
        _ticker = _tickerGo.AddComponent<Ticker>();
        _ticker.Begin(items);
        Log.Msg($"[tour] 开始遍历 {items.Count} 件物品的 tooltip（Esc 停止）。");
    }

    internal static void Stop()
    {
        if (_ticker != null) { _ticker.End(); _ticker = null; }
        if (_tickerGo != null)
        {
            try { UnityEngine.Object.Destroy(_tickerGo); } catch { }
            _tickerGo = null;
        }
        try { OverlayHandler.current?.HideTooltip(); } catch { }
    }

    /// <summary>每帧在原版悬停处理之后把当前物品的 tooltip 重新摆到屏幕中心，加载完即换下一件。</summary>
    internal sealed class Ticker : MonoBehaviour
    {
        private readonly List<GameItemElement> _items = new();
        private int _index = -1;
        private int _shown;
        private int _failed;
        private RichText? _current;
        private float _shownAt;
        private bool _active;

        internal void Begin(List<GameItemElement> items)
        {
            _items.AddRange(items);
            _active = true;
            MoveNext();
        }

        internal void End() => _active = false;

        private void LateUpdate()
        {
            if (!_active) return;
            try
            {
                if (Input.GetKeyDown(KeyCode.Escape) || !ModSettings.Debug
                    || EmporiumEntry.Instance == null || OverlayHandler.current == null)
                {
                    TooltipTour.Stop();
                    return;
                }

                if (_current != null)
                {
                    var center = new Vector2(Screen.width * 0.5f, Screen.height * 0.5f);
                    OverlayHandler.current.ShowTooltip(center, _current, WidthFor(_items[_index]));
                    if (Time.unscaledTime - _shownAt >= MinShowSeconds) MoveNext();
                }
                else
                {
                    MoveNext();
                }
            }
            catch (Exception ex)
            {
                Log.Warn("TooltipTour.Tick", ex);
                MoveNext();
            }
        }

        /// <summary>前进到下一件能成功构建的物品；跳过失败的；走完就收尾。循环实现，避免连续失败递归。</summary>
        private void MoveNext()
        {
            while (_active && ++_index < _items.Count)
            {
                var el = _items[_index];
                RichText? rt = null;
                try { rt = el.GetTooltip(); }
                catch (Exception ex) { _failed++; Log.Warn("TooltipTour.Item", ex); }

                if (rt == null) { _failed++; continue; }

                string name = GameRead.ItemDisplayName(el);
                string caption = $"({_index + 1}/{_items.Count}) {(name.Length > 0 ? name : "?")} · Esc";
                _current = WithCaption(rt, caption);
                _shown++;
                _shownAt = Time.unscaledTime;
                return;
            }
            Finish();
        }

        private void Finish()
        {
            if (!_active) return;
            Log.Msg($"[tour] 遍历结束：显示={_shown} 跳过/失败={_failed} 总数={_items.Count}");
            TooltipTour.Stop();
        }
    }

    /// <summary>与原版 ItemTooltipHandler 一致的宽度档位。</summary>
    private static int WidthFor(GameItemElement el)
    {
        try
        {
            if (el.IsTag("MACHINE_MANUAL_TAG")) return 120;
            if (el.IsTag("FEED_DISPENSER_TAG")) return 90;
            if (el.IsGameItemType("MACHINE")) return 72;
        }
        catch { }
        return 60;
    }

    /// <summary>
    /// 在已构建的 RichText 顶部加一行进度标题（前景/背景/纯文本三层同步前置，下划线/删除层非空时也前置），
    /// 重算框宽与行高。直接交给 ShowTooltip，不再经过 Build，因此不会触发本作的换片/折行补丁。
    /// </summary>
    private static RichText WithCaption(RichText src, string caption)
    {
        string cap = caption + "\n";
        string fg = cap + (src.richTextForeground ?? "");
        string bg = cap + (src.richTextBackground ?? "");
        string naked = cap + (src.nakedText ?? "");
        string ul = string.IsNullOrEmpty(src.richTextUnderline) ? (src.richTextUnderline ?? "") : cap + src.richTextUnderline;
        string st = string.IsNullOrEmpty(src.richTextStrikethrough) ? (src.richTextStrikethrough ?? "") : cap + src.richTextStrikethrough;
        int width = Math.Max(src.recommendedWidth, TooltipWidthFix.VisibleWidth(caption));
        int height = src.recommendedHeight + 1;
        return new RichText(naked, st, ul, fg, bg, width, height, src.isTruncated);
    }
}
